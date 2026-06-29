defmodule MissivaWeb.WebhookController do
  use MissivaWeb, :controller

  alias Missiva.Channels
  alias Missiva.Channels.Adapter
  alias Missiva.Messaging
  alias Missiva.Webhooks

  action_fallback MissivaWeb.FallbackController

  @spec ingest(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def ingest(conn, %{"token" => token}) do
    with {:ok, channel_config} <- Channels.fetch_channel_config_by_inbound_token(token),
         adapter = Adapter.resolve(channel_config.channel),
         :ok <- adapter.verify(conn, channel_config) do
      conn
      |> adapter.parse()
      |> handle(channel_config)

      send_resp(conn, :no_content, "")
    end
  end

  defp handle({:dlr, %{provider_message_id: provider_message_id} = dlr}, channel_config) do
    with {:ok, message} <- Messaging.get_message_by_provider_id(provider_message_id),
         true <- message.tenant_id == channel_config.tenant_id do
      Messaging.record_event(message, %{status: dlr.status, provider_raw_status: dlr.raw_status})
    end

    :ok
  end

  defp handle({:inbound, normalized}, channel_config) do
    case Webhooks.fetch_webhook(channel_config.tenant, :inbound) do
      {:ok, webhook} ->
        Webhooks.deliver(
          webhook,
          %{channel: channel_config.channel, message: normalized},
          System.system_time(:second)
        )

      {:error, :not_found} ->
        :ok
    end
  end

  defp handle(:ignore, _channel_config), do: :ok
end
