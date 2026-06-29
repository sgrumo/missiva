defmodule Missiva.Messaging.DispatchWorker do
  @moduledoc """
  Asynchronously dispatches a queued message to its channel provider.

  The raw recipient and content travel in the job's encrypted `payload` arg
  (never persisted in the clear, never written to the `Message`). The worker
  resolves the channel's sender, calls the provider, and records the outcome as
  a delivery event: a provider message id advances the message to `:sent`, a
  transient failure is retried with backoff, a permanent failure (or exhausted
  retries) marks it `:failed`.
  """

  use Oban.Worker, queue: :dispatch, max_attempts: 5

  alias Missiva.Channels
  alias Missiva.Channels.Sender
  alias Missiva.Channels.Sender.Outbound
  alias Missiva.Messaging
  alias Missiva.Messaging.RateLimiter
  alias Missiva.Vault

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"message_id" => message_id}} = job) do
    case Messaging.fetch_message(message_id) do
      {:error, :not_found} -> {:cancel, :message_not_found}
      {:ok, %{status: :queued} = message} -> dispatch(message, job)
      {:ok, _message} -> :ok
    end
  end

  defp dispatch(message, job) do
    case rate_limit(message) do
      :ok ->
        send_to_provider(message, job)

      {:error, :rate_limited, retry_after} ->
        emit(:throttled, message.channel)
        {:snooze, retry_after}
    end
  end

  defp rate_limit(message) do
    case Channels.dispatch_limit(message.tenant_id, message.channel) do
      :unlimited ->
        :ok

      {:limited, per_minute, burst} ->
        RateLimiter.take({message.tenant_id, message.channel}, per_minute, burst)
    end
  end

  defp send_to_provider(message, %Oban.Job{args: args} = job) do
    case Channels.fetch_active_provider(message.channel) do
      {:error, :not_found} ->
        fail(message, :no_active_provider)
        {:cancel, :no_active_provider}

      {:ok, provider} ->
        message
        |> build_outbound(provider, args)
        |> Sender.resolve(message.channel).send()
        |> handle_result(message, job)
    end
  end

  defp build_outbound(message, provider, %{"payload" => payload}) do
    %{"recipient" => recipient, "content" => content} = decrypt(payload)

    %Outbound{
      message_id: message.id,
      channel: message.channel,
      recipient: recipient,
      content: content,
      credentials: provider.credentials
    }
  end

  defp handle_result({:ok, %{provider_message_id: provider_message_id}}, message, _job) do
    emit(:sent, message.channel)
    record(message, %{status: :sent, provider_message_id: provider_message_id})
  end

  defp handle_result({:error, :permanent, reason}, message, _job) do
    fail(message, reason)
    {:cancel, reason}
  end

  defp handle_result({:error, :transient, reason}, message, %Oban.Job{} = job) do
    if job.attempt >= job.max_attempts do
      fail(message, reason)
      :ok
    else
      {:error, reason}
    end
  end

  defp fail(message, reason) do
    emit(:failed, message.channel)
    _ = record(message, %{status: :failed, failure_reason: format(reason)})
    :ok
  end

  defp record(message, attrs) do
    case Messaging.record_event(message, attrs) do
      {:ok, _message} -> :ok
      error -> error
    end
  end

  defp decrypt(payload) do
    payload
    |> Base.decode64!()
    |> Vault.decrypt!()
    |> Jason.decode!()
  end

  defp emit(event, channel) do
    :telemetry.execute([:missiva, :dispatch, event], %{count: 1}, %{channel: channel})
  end

  defp format(reason) when is_binary(reason), do: reason
  defp format(reason), do: inspect(reason)
end
