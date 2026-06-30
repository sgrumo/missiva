defmodule Missiva.Channels.Adapters.Telegram do
  @moduledoc """
  Authenticates and parses Telegram Bot API webhook callbacks.

  Authenticity rests on the `X-Telegram-Bot-Api-Secret-Token` header, which
  Telegram echoes from the secret set at `setWebhook` time; we set that secret
  to the channel's inbound token, so verification hashes the header and compares
  it to the stored `inbound_token_hash`. Telegram bot sends have no delivery
  receipts, so the adapter only normalizes `message` updates into inbound
  messages — every other update kind is ignored.
  """

  @behaviour Missiva.Channels.Adapter

  alias Missiva.Channels.ChannelConfig

  @secret_header "x-telegram-bot-api-secret-token"

  @impl true
  def verify(conn, %ChannelConfig{inbound_token_hash: hash}) do
    case Plug.Conn.get_req_header(conn, @secret_header) do
      [secret] ->
        if Plug.Crypto.secure_compare(ChannelConfig.hash_token(secret), hash) do
          :ok
        else
          {:error, :unauthorized}
        end

      _ ->
        {:error, :unauthorized}
    end
  end

  @impl true
  def parse(%Plug.Conn{body_params: %{"message" => %{"chat" => %{"id" => chat_id}} = message}}) do
    {:inbound,
     %{
       "from" => to_string(chat_id),
       "text" => message["text"],
       "provider_message_id" => to_string(message["message_id"]),
       "raw" => message
     }}
  end

  def parse(%Plug.Conn{}), do: :ignore
end
