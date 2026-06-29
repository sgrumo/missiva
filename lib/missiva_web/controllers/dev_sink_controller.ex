defmodule MissivaWeb.DevSinkController do
  use MissivaWeb, :controller

  alias MissivaWeb.CacheBodyReader

  @spec receive(Plug.Conn.t(), map()) :: Plug.Conn.t()
  def receive(conn, %{"token" => token}) do
    signature =
      case get_req_header(conn, Missiva.Webhooks.Signature.header()) do
        [value | _] -> value
        [] -> nil
      end

    Phoenix.PubSub.broadcast(
      Missiva.PubSub,
      "playground_sink:" <> token,
      {:forward, CacheBodyReader.raw_body(conn), signature}
    )

    send_resp(conn, :ok, "")
  end
end
