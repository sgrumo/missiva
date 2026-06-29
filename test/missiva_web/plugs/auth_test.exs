defmodule MissivaWeb.Plugs.AuthTest do
  use MissivaWeb.ConnCase, async: true

  alias Missiva.Accounts.ApiKey
  alias Missiva.Repo
  alias MissivaWeb.Plugs.Auth

  defp call(conn), do: Auth.call(conn, Auth.init([]))

  describe "with a valid API key" do
    setup do
      api_key = insert(:api_key)
      {:ok, api_key: api_key}
    end

    test "assigns the current tenant and api key", %{conn: conn, api_key: api_key} do
      conn = conn |> authenticate(api_key) |> call()

      refute conn.halted
      assert conn.assigns.current_tenant.id == api_key.tenant.id
      assert conn.assigns.current_api_key.id == api_key.id
    end

    test "records last_used_at", %{conn: conn, api_key: api_key} do
      assert is_nil(api_key.last_used_at)

      conn |> authenticate(api_key) |> call()

      assert %ApiKey{last_used_at: %DateTime{}} = Repo.get!(ApiKey, api_key.id)
    end
  end

  describe "rejects the request" do
    test "when the authorization header is missing", %{conn: conn} do
      conn = call(conn)

      assert conn.halted
      assert conn.status == 401
    end

    test "when the scheme is not Bearer", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Basic mva_whatever")
        |> call()

      assert conn.halted
      assert conn.status == 401
    end

    test "when the token is unknown", %{conn: conn} do
      conn =
        conn
        |> put_req_header("authorization", "Bearer mva_does_not_exist")
        |> call()

      assert conn.halted
      assert conn.status == 401
    end

    test "when the key is revoked", %{conn: conn} do
      api_key = insert(:api_key, status: :revoked)

      conn = conn |> authenticate(api_key) |> call()

      assert conn.halted
      assert conn.status == 401
    end

    test "when the tenant is suspended", %{conn: conn} do
      api_key = insert(:api_key, tenant: build(:tenant, status: :suspended))

      conn = conn |> authenticate(api_key) |> call()

      assert conn.halted
      assert conn.status == 401
    end
  end
end
