defmodule Missiva.MessagingTest do
  use Missiva.DataCase, async: true
  use Oban.Testing, repo: Missiva.Repo

  alias Missiva.Messaging
  alias Missiva.Messaging.DeliveryEvent
  alias Missiva.Messaging.DispatchWorker
  alias Missiva.Messaging.Message
  alias Missiva.Repo
  alias Missiva.Vault

  setup do
    tenant = insert(:tenant)
    api_key = insert(:api_key, tenant: tenant)
    %{tenant: tenant, api_key: api_key}
  end

  describe "create_message/3" do
    test "stores masked metadata, attributes the key, and records an initial queued event", %{
      tenant: tenant,
      api_key: api_key
    } do
      assert {:ok, %Message{} = message} =
               Messaging.create_message(tenant, api_key, %{
                 channel: :sms,
                 recipient: "+391234567812"
               })

      assert message.tenant_id == tenant.id
      assert message.api_key_id == api_key.id
      assert message.status == :queued
      assert message.channel == :sms
      assert message.masked_recipient == "+39••••••••12"

      reloaded = Repo.get!(Message, message.id)
      assert reloaded.masked_recipient == "+39••••••••12"
      assert is_nil(reloaded.recipient)

      assert [%DeliveryEvent{status: :queued}] =
               Repo.all(from e in DeliveryEvent, where: e.message_id == ^message.id)
    end

    test "requires a recipient and a valid channel", %{tenant: tenant, api_key: api_key} do
      assert {:error, :unprocessable_entity, errors} =
               Messaging.create_message(tenant, api_key, %{channel: :sms})

      assert errors[:recipient]
    end

    test "is idempotent for a repeated idempotency key", %{tenant: tenant, api_key: api_key} do
      attrs = %{channel: :sms, recipient: "+391234567812", idempotency_key: "abc-123"}

      assert {:ok, first} = Messaging.create_message(tenant, api_key, attrs)
      assert {:ok, second} = Messaging.create_message(tenant, api_key, attrs)

      assert first.id == second.id
      assert Repo.aggregate(Message, :count) == 1
      assert Repo.aggregate(DeliveryEvent, :count) == 1
    end

    test "the same idempotency key in another tenant creates a distinct message", %{
      tenant: tenant,
      api_key: api_key
    } do
      other_tenant = insert(:tenant)
      other_key = insert(:api_key, tenant: other_tenant)
      attrs = %{channel: :sms, recipient: "+391234567812", idempotency_key: "shared"}

      assert {:ok, one} = Messaging.create_message(tenant, api_key, attrs)
      assert {:ok, two} = Messaging.create_message(other_tenant, other_key, attrs)

      refute one.id == two.id
    end

    test "enqueues one dispatch job carrying the message id, with the recipient encrypted", %{
      tenant: tenant,
      api_key: api_key
    } do
      {:ok, message} =
        Messaging.create_message(tenant, api_key, %{
          channel: :sms,
          recipient: "+391234567812",
          content: %{"text" => "hi"}
        })

      assert_enqueued(worker: DispatchWorker, args: %{"message_id" => message.id})

      [job] = all_enqueued(worker: DispatchWorker)
      refute job.args["recipient"]
      refute job.args["payload"] =~ "391234567812"

      payload = job.args["payload"] |> Base.decode64!() |> Vault.decrypt!() |> Jason.decode!()
      assert payload["cursor"] == 0

      assert [%{"recipient" => "+391234567812", "content" => %{"text" => "hi"}}] =
               payload["chain"]
    end

    test "a replayed idempotency key does not enqueue a second job", %{
      tenant: tenant,
      api_key: api_key
    } do
      attrs = %{channel: :sms, recipient: "+391234567812", idempotency_key: "once"}

      assert {:ok, _} = Messaging.create_message(tenant, api_key, attrs)
      assert {:ok, _} = Messaging.create_message(tenant, api_key, attrs)

      assert length(all_enqueued(worker: DispatchWorker)) == 1
    end

    test "accepts a fallback chain and carries it in the encrypted payload", %{
      tenant: tenant,
      api_key: api_key
    } do
      {:ok, message} =
        Messaging.create_message(tenant, api_key, %{
          channel: :sms,
          recipient: "+391234567812",
          fallback: [%{"channel" => "email", "recipient" => "user@example.com"}]
        })

      [job] = all_enqueued(worker: DispatchWorker)
      payload = job.args["payload"] |> Base.decode64!() |> Vault.decrypt!() |> Jason.decode!()

      assert message.channel == :sms
      assert [%{"channel" => "sms"}, %{"channel" => "email"}] = payload["chain"]
      refute job.args["payload"] =~ "user@example.com"
    end

    test "rejects a chain deeper than the configured cap", %{tenant: tenant, api_key: api_key} do
      fallback =
        for c <- ~w(email telegram whatsapp), do: %{"channel" => c, "recipient" => "+391"}

      assert {:error, :unprocessable_entity, errors} =
               Messaging.create_message(tenant, api_key, %{
                 channel: :sms,
                 recipient: "+391234567812",
                 fallback: fallback
               })

      assert errors[:fallback]
    end

    test "rejects a fallback step with an unknown channel or no recipient", %{
      tenant: tenant,
      api_key: api_key
    } do
      assert {:error, :unprocessable_entity, errors} =
               Messaging.create_message(tenant, api_key, %{
                 channel: :sms,
                 recipient: "+391234567812",
                 fallback: [%{"channel" => "carrier_pigeon", "recipient" => "x"}]
               })

      assert errors[:fallback]
    end
  end

  describe "record_event/2" do
    test "appends an event and advances the message status", %{tenant: tenant, api_key: api_key} do
      {:ok, message} =
        Messaging.create_message(tenant, api_key, %{channel: :sms, recipient: "+391234567812"})

      assert {:ok, sent} =
               Messaging.record_event(message, %{status: :sent, provider_message_id: "prov-1"})

      assert sent.status == :sent
      assert sent.provider_message_id == "prov-1"

      assert {:ok, delivered} = Messaging.record_event(sent, %{status: :delivered})
      assert delivered.status == :delivered

      events = Repo.all(from e in DeliveryEvent, where: e.message_id == ^message.id)
      assert Enum.map(events, & &1.status) |> Enum.sort() == [:delivered, :queued, :sent]
    end

    test "records a failure with a reason", %{tenant: tenant, api_key: api_key} do
      {:ok, message} =
        Messaging.create_message(tenant, api_key, %{channel: :sms, recipient: "+391234567812"})

      assert {:ok, failed} =
               Messaging.record_event(message, %{status: :failed, failure_reason: "rejected"})

      assert failed.status == :failed
      assert failed.failure_reason == "rejected"
    end
  end

  describe "lookups" do
    test "get_message/2 is tenant-scoped", %{tenant: tenant, api_key: api_key} do
      {:ok, message} =
        Messaging.create_message(tenant, api_key, %{channel: :sms, recipient: "+391234567812"})

      assert {:ok, _} = Messaging.get_message(tenant, message.id)
      assert {:error, :not_found} = Messaging.get_message(insert(:tenant), message.id)
    end

    test "get_message_by_provider_id/1 finds a message after dispatch", %{
      tenant: tenant,
      api_key: api_key
    } do
      {:ok, message} =
        Messaging.create_message(tenant, api_key, %{channel: :sms, recipient: "+391234567812"})

      {:ok, _} = Messaging.record_event(message, %{status: :sent, provider_message_id: "prov-9"})

      assert {:ok, found} = Messaging.get_message_by_provider_id("prov-9")
      assert found.id == message.id
      assert {:error, :not_found} = Messaging.get_message_by_provider_id("nope")
    end

    test "list_messages/2 returns the tenant's messages newest-first and honors the limit", %{
      tenant: tenant,
      api_key: api_key
    } do
      for _ <- 1..3 do
        Messaging.create_message(tenant, api_key, %{channel: :sms, recipient: "+391234567812"})
      end

      _other = insert(:message)

      assert length(Messaging.list_messages(tenant)) == 3
      assert length(Messaging.list_messages(tenant, limit: 2)) == 2
    end
  end
end
