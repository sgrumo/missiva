defmodule MissivaWeb.MessageController do
  use MissivaWeb, :controller

  alias Missiva.Messaging

  action_fallback MissivaWeb.FallbackController

  @spec create(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def create(conn, params) do
    attrs = %{
      channel: params["channel"],
      recipient: params["recipient"],
      idempotency_key: idempotency_key(conn)
    }

    with {:ok, message} <-
           Messaging.create_message(
             conn.assigns.current_tenant,
             conn.assigns.current_api_key,
             attrs
           ) do
      conn
      |> put_status(:accepted)
      |> render(:show, message: message)
    end
  end

  defp idempotency_key(conn) do
    case get_req_header(conn, "idempotency-key") do
      [key | _] -> key
      [] -> nil
    end
  end
end
