defmodule Missiva.Messaging.DispatchWorkerTest do
  use Missiva.DataCase, async: true
  use Oban.Testing, repo: Missiva.Repo

  alias Missiva.Messaging
  alias Missiva.Messaging.DispatchWorker
  alias Missiva.Messaging.Message
  alias Missiva.Vault

  setup do
    tenant = insert(:tenant)
    api_key = insert(:api_key, tenant: tenant)
    %{tenant: tenant, api_key: api_key}
  end

  defp enqueue(tenant, api_key, attrs) do
    base = %{channel: :sms, recipient: "+391234567812"}
    {:ok, message} = Messaging.create_message(tenant, api_key, Map.merge(base, attrs))

    job =
      Enum.find(all_enqueued(worker: DispatchWorker), &(&1.args["message_id"] == message.id))

    {message, job.args}
  end

  defp args_at(message_id, cursor) do
    Enum.find_value(all_enqueued(worker: DispatchWorker), fn job ->
      payload = job.args["payload"] |> Base.decode64!() |> Vault.decrypt!() |> Jason.decode!()
      if job.args["message_id"] == message_id and payload["cursor"] == cursor, do: job.args
    end)
  end

  defp status(id), do: Repo.get!(Message, id).status

  test "dispatches via the sender and advances the message to sent", ctx do
    insert(:provider_credential, channel: :sms)
    {message, args} = enqueue(ctx.tenant, ctx.api_key, %{})

    assert :ok = perform_job(DispatchWorker, args)

    reloaded = Repo.get!(Message, message.id)
    assert reloaded.status == :sent
    assert String.starts_with?(reloaded.provider_message_id, "loop_")
  end

  test "retries on a transient failure while attempts remain", ctx do
    insert(:provider_credential, channel: :sms)
    {message, args} = enqueue(ctx.tenant, ctx.api_key, %{content: %{"simulate" => "transient"}})

    assert {:error, :simulated_transient_failure} =
             perform_job(DispatchWorker, args, attempt: 1, max_attempts: 5)

    assert status(message.id) == :queued
  end

  test "fails the message when transient retries are exhausted (no fallback)", ctx do
    insert(:provider_credential, channel: :sms)
    {message, args} = enqueue(ctx.tenant, ctx.api_key, %{content: %{"simulate" => "transient"}})

    assert {:cancel, :simulated_transient_failure} =
             perform_job(DispatchWorker, args, attempt: 5, max_attempts: 5)

    reloaded = Repo.get!(Message, message.id)
    assert reloaded.status == :failed
    assert reloaded.failure_reason =~ "simulated_transient_failure"
  end

  test "cancels and fails the message on a permanent failure", ctx do
    insert(:provider_credential, channel: :sms)
    {message, args} = enqueue(ctx.tenant, ctx.api_key, %{content: %{"simulate" => "permanent"}})

    assert {:cancel, :simulated_permanent_failure} = perform_job(DispatchWorker, args)
    assert status(message.id) == :failed
  end

  test "cancels and fails when no active provider exists for the channel", ctx do
    {message, args} =
      enqueue(ctx.tenant, ctx.api_key, %{channel: :email, recipient: "user@example.com"})

    assert {:cancel, :no_active_provider} = perform_job(DispatchWorker, args)
    assert status(message.id) == :failed
  end

  test "snoozes the job (backpressure) when the channel rate limit is exhausted", ctx do
    insert(:provider_credential, channel: :sms)

    insert(:channel_config,
      tenant: ctx.tenant,
      channel: :sms,
      rate_limit_per_minute: 1,
      rate_limit_burst: 1
    )

    {first, first_args} = enqueue(ctx.tenant, ctx.api_key, %{})
    {second, second_args} = enqueue(ctx.tenant, ctx.api_key, %{})

    assert :ok = perform_job(DispatchWorker, first_args)
    assert {:snooze, secs} = perform_job(DispatchWorker, second_args)

    assert secs >= 1
    assert status(first.id) == :sent
    assert status(second.id) == :queued
  end

  test "is a no-op when the message has already left the queued state", ctx do
    insert(:provider_credential, channel: :sms)
    {message, args} = enqueue(ctx.tenant, ctx.api_key, %{})
    {:ok, _} = Messaging.record_event(message, %{status: :sent, provider_message_id: "prov-x"})

    assert :ok = perform_job(DispatchWorker, args)

    reloaded = Repo.get!(Message, message.id)
    assert reloaded.status == :sent
    assert reloaded.provider_message_id == "prov-x"
  end

  test "cancels when the message no longer exists" do
    args = %{
      "message_id" => Ecto.UUID.generate(),
      "channel" => "sms",
      "payload" => "ignored"
    }

    assert {:cancel, :message_not_found} = perform_job(DispatchWorker, args)
  end

  describe "fallback chain" do
    test "falls back to the next channel under the same id and sends", ctx do
      insert(:provider_credential, channel: :sms)
      insert(:provider_credential, channel: :email)

      {:ok, message} =
        Messaging.create_message(ctx.tenant, ctx.api_key, %{
          channel: :sms,
          recipient: "+391234567812",
          content: %{"simulate" => "permanent"},
          fallback: [%{"channel" => "email", "recipient" => "user@example.com"}]
        })

      assert :ok = perform_job(DispatchWorker, args_at(message.id, 0))

      requeued = Repo.get!(Message, message.id)
      assert requeued.channel == :email
      assert requeued.status == :queued

      assert :ok = perform_job(DispatchWorker, args_at(message.id, 1))

      done = Repo.get!(Message, message.id)
      assert done.status == :sent
      assert done.channel == :email

      {:ok, with_events} = Messaging.get_message(ctx.tenant, message.id)

      assert [{:queued, :sms}, {:failed, :sms}, {:sent, :email}] =
               Enum.map(with_events.delivery_events, &{&1.status, &1.channel})
    end

    test "marks the message failed when the whole chain is exhausted", ctx do
      insert(:provider_credential, channel: :sms)
      insert(:provider_credential, channel: :email)

      {:ok, message} =
        Messaging.create_message(ctx.tenant, ctx.api_key, %{
          channel: :sms,
          recipient: "+391234567812",
          content: %{"simulate" => "permanent"},
          fallback: [
            %{
              "channel" => "email",
              "recipient" => "u@e.com",
              "content" => %{"simulate" => "permanent"}
            }
          ]
        })

      assert :ok = perform_job(DispatchWorker, args_at(message.id, 0))
      assert {:cancel, _} = perform_job(DispatchWorker, args_at(message.id, 1))

      assert status(message.id) == :failed
    end

    test "a not-permitted condition triggers fallback", ctx do
      insert(:provider_credential, channel: :sms)
      insert(:provider_credential, channel: :email)

      {:ok, message} =
        Messaging.create_message(ctx.tenant, ctx.api_key, %{
          channel: :sms,
          recipient: "+391234567812",
          content: %{"simulate" => "not_permitted"},
          fallback: [%{"channel" => "email", "recipient" => "user@example.com"}]
        })

      assert :ok = perform_job(DispatchWorker, args_at(message.id, 0))
      assert :ok = perform_job(DispatchWorker, args_at(message.id, 1))

      assert status(message.id) == :sent
    end

    test "a new_message step forks a linked message that carries the alternate content", ctx do
      insert(:provider_credential, channel: :sms)
      insert(:provider_credential, channel: :email)

      {:ok, message} =
        Messaging.create_message(ctx.tenant, ctx.api_key, %{
          channel: :sms,
          recipient: "+391234567812",
          content: %{"simulate" => "permanent"},
          fallback: [
            %{
              "channel" => "email",
              "recipient" => "user@example.com",
              "content" => %{"body" => "alt"},
              "new_message" => true
            }
          ]
        })

      assert :ok = perform_job(DispatchWorker, args_at(message.id, 0))

      original = Repo.get!(Message, message.id)
      assert original.status == :failed

      forked = Repo.get_by!(Message, fallback_of_id: message.id)
      assert forked.channel == :email
      assert forked.status == :queued

      assert :ok = perform_job(DispatchWorker, args_at(forked.id, 1))
      assert status(forked.id) == :sent
    end
  end
end
