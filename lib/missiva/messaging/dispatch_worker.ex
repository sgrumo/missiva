defmodule Missiva.Messaging.DispatchWorker do
  @moduledoc """
  Asynchronously dispatches a queued message to its channel provider.

  The job payload carries the full **fallback chain** and a cursor, encrypted at
  rest (never persisted in the clear, never written to the `Message`). The worker
  attempts the step at the cursor: a provider message id advances the message to
  `:sent`; a transient failure is retried with backoff; a permanent failure, a
  not-permitted condition, or exhausted retries **falls over** to the next step
  in the chain — re-queuing the same message (same id) or forking a new linked
  message — until the chain or the configured depth is exhausted, at which point
  the message is marked `:failed`.
  """

  use Oban.Worker, queue: :dispatch, max_attempts: 5

  alias Missiva.Channels
  alias Missiva.Channels.Sender
  alias Missiva.Channels.Sender.Outbound
  alias Missiva.Messaging
  alias Missiva.Messaging.RateLimiter
  alias Missiva.Vault

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"message_id" => message_id, "payload" => payload}} = job) do
    case Messaging.fetch_message(message_id) do
      {:error, :not_found} ->
        {:cancel, :message_not_found}

      {:ok, %{status: :queued} = message} ->
        %{"chain" => chain, "cursor" => cursor} = decrypt(payload)
        step = Enum.at(chain, cursor)

        if stale?(message, step) do
          :ok
        else
          attempt(message, step, chain, cursor, job)
        end

      {:ok, _message} ->
        :ok
    end
  end

  defp attempt(message, step, chain, cursor, job) do
    case rate_limit(message) do
      :ok ->
        send_step(message, step, chain, cursor, job)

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

  defp send_step(message, step, chain, cursor, job) do
    case Channels.fetch_active_provider(message.channel) do
      {:error, :not_found} ->
        exhaust_channel(message, chain, cursor, :no_active_provider)

      {:ok, provider} ->
        message
        |> build_outbound(provider, step)
        |> Sender.resolve(message.channel).send()
        |> handle_result(message, chain, cursor, job)
    end
  end

  defp build_outbound(message, provider, step) do
    %Outbound{
      message_id: message.id,
      channel: message.channel,
      recipient: step["recipient"],
      content: step["content"],
      credentials: provider.credentials
    }
  end

  defp handle_result(
         {:ok, %{provider_message_id: provider_message_id}},
         message,
         _chain,
         _cursor,
         _job
       ) do
    emit(:sent, message.channel)

    record(message, %{
      status: :sent,
      channel: message.channel,
      provider_message_id: provider_message_id
    })
  end

  defp handle_result({:error, :transient, reason}, message, chain, cursor, %Oban.Job{} = job) do
    if job.attempt >= job.max_attempts do
      exhaust_channel(message, chain, cursor, reason)
    else
      {:error, reason}
    end
  end

  defp handle_result({:error, kind, reason}, message, chain, cursor, _job)
       when kind in [:permanent, :not_permitted] do
    exhaust_channel(message, chain, cursor, reason)
  end

  defp exhaust_channel(message, chain, cursor, reason) do
    next = cursor + 1

    if next < length(chain) and next < chain_cap() do
      emit(:fell_back, message.channel)
      fall_back(message, chain, next, reason)
    else
      fail(message, reason)
      {:cancel, reason}
    end
  end

  defp fall_back(message, chain, next, reason) do
    next_step = Enum.at(chain, next)

    result =
      if next_step["new_message"] do
        Messaging.fork_to_fallback(message, reason, chain, next)
      else
        Messaging.advance_to_fallback(message, reason, chain, next)
      end

    case result do
      {:ok, _message} -> :ok
      error -> error
    end
  end

  defp fail(message, reason) do
    emit(:failed, message.channel)

    _ =
      record(message, %{
        status: :failed,
        channel: message.channel,
        provider_raw_status: format(reason),
        failure_reason: format(reason)
      })

    :ok
  end

  defp record(message, attrs) do
    case Messaging.record_event(message, attrs) do
      {:ok, _message} -> :ok
      error -> error
    end
  end

  defp stale?(message, step), do: to_string(message.channel) != step["channel"]

  defp decrypt(payload) do
    payload
    |> Base.decode64!()
    |> Vault.decrypt!()
    |> Jason.decode!()
  end

  defp chain_cap, do: Application.get_env(:missiva, :fallback_max_depth, 3)

  defp emit(event, channel) do
    :telemetry.execute([:missiva, :dispatch, event], %{count: 1}, %{channel: channel})
  end

  defp format(reason) when is_binary(reason), do: reason
  defp format(reason), do: inspect(reason)
end
