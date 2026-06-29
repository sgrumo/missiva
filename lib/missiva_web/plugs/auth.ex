defmodule MissivaWeb.Plugs.Auth do
  @moduledoc false

  import Plug.Conn

  alias Missiva.Accounts

  @spec init(Plug.opts()) :: Plug.opts()
  def init(opts), do: opts

  @spec call(Plug.Conn.t(), Plug.opts()) :: Plug.Conn.t()
  def call(conn, _opts) do
    with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
         {:ok, api_key} <- Accounts.verify_api_key(token) do
      Accounts.touch_api_key(api_key)

      conn
      |> assign(:current_tenant, api_key.tenant)
      |> assign(:current_api_key, api_key)
    else
      _ ->
        conn
        |> put_status(:unauthorized)
        |> Phoenix.Controller.json(%{errors: %{detail: "Unauthorized"}})
        |> halt()
    end
  end
end
