defmodule Missiva.Channels.Senders.Telegram do
  @moduledoc """
  Sends an outbound message through the Telegram Bot API `sendMessage` method.

  Credentials carry the bot token (`"bot_token"`); the recipient is a Telegram
  `chat_id` and the text is read from `content["text"]` (with an optional
  `content["parse_mode"]`). A `403` reply (the bot is blocked or cannot initiate
  the conversation) is reported as `:not_permitted` so dispatch falls over to the
  next channel in the chain; `429`/`5xx`/transport errors are transient; every
  other Bot API error is permanent.
  """

  @behaviour Missiva.Channels.Sender

  alias Missiva.Channels.Sender.Outbound

  @base_url "https://api.telegram.org"

  @impl true
  def send(%Outbound{credentials: %{"bot_token" => token}, recipient: chat_id, content: content}) do
    "#{@base_url}/bot#{token}/sendMessage"
    |> Req.post([json: body(chat_id, content)] ++ options())
    |> handle()
  end

  def send(%Outbound{}), do: {:error, :permanent, :missing_bot_token}

  defp body(chat_id, content) do
    %{chat_id: chat_id, text: content["text"]}
    |> maybe_put(:parse_mode, content["parse_mode"])
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp handle({:ok, %Req.Response{status: 200, body: %{"ok" => true, "result" => result}}}) do
    {:ok, %{provider_message_id: to_string(result["message_id"])}}
  end

  defp handle({:ok, %Req.Response{status: status, body: body}}) do
    classify(status, describe(body))
  end

  defp handle({:error, reason}) do
    {:error, :transient, reason}
  end

  defp classify(status, reason) when status == 429 or status >= 500 do
    {:error, :transient, reason}
  end

  defp classify(403, reason), do: {:error, :not_permitted, reason}
  defp classify(_status, reason), do: {:error, :permanent, reason}

  defp describe(%{"description" => description}), do: description
  defp describe(body), do: inspect(body)

  defp options do
    [retry: false] ++ Application.get_env(:missiva, :telegram_req_options, [])
  end
end
