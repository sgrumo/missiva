defmodule MissivaWeb.ConnCase do
  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint MissivaWeb.Endpoint

      use MissivaWeb, :verified_routes

      import Plug.Conn
      import Phoenix.ConnTest
      import MissivaWeb.ConnCase
      import Missiva.Factory
    end
  end

  setup tags do
    Missiva.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc """
  Adds the API key's bearer token to the connection for authenticated API tests.
  """
  @spec authenticate(Plug.Conn.t(), Missiva.Accounts.ApiKey.t()) :: Plug.Conn.t()
  def authenticate(conn, %Missiva.Accounts.ApiKey{token: token}) when is_binary(token) do
    Plug.Conn.put_req_header(conn, "authorization", "Bearer " <> token)
  end
end
