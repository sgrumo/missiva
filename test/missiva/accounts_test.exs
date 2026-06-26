defmodule Missiva.AccountsTest do
  use Missiva.DataCase, async: true

  alias Missiva.Accounts
  alias Missiva.Accounts.ApiKey
  alias Missiva.Accounts.Operator
  alias Missiva.Accounts.Tenant

  describe "register_tenant/2" do
    test "creates a tenant and its operator atomically" do
      assert {:ok, %{tenant: tenant, operator: operator}} =
               Accounts.register_tenant(
                 %{name: "Acme"},
                 %{email: "owner@acme.test", password: "supersecret123"}
               )

      assert %Tenant{name: "Acme", status: :active} = tenant
      assert %Operator{email: "owner@acme.test", tenant_id: tenant_id} = operator
      assert tenant_id == tenant.id
      assert operator.hashed_password
      refute operator.hashed_password == "supersecret123"
    end

    test "rolls back the tenant when the operator is invalid" do
      assert {:error, :unprocessable_entity, errors} =
               Accounts.register_tenant(
                 %{name: "Acme"},
                 %{email: "not-an-email", password: "short"}
               )

      assert errors[:email]
      assert errors[:password]
      assert Repo.aggregate(Tenant, :count) == 0
    end

    test "rejects a duplicate operator email" do
      insert(:operator, email: "dup@acme.test")

      assert {:error, :unprocessable_entity, errors} =
               Accounts.register_tenant(
                 %{name: "Other"},
                 %{email: "dup@acme.test", password: "supersecret123"}
               )

      assert errors[:email]
    end
  end

  describe "authenticate_operator/2" do
    test "returns the operator with valid credentials" do
      operator = insert(:operator)
      assert {:ok, authed} = Accounts.authenticate_operator(operator.email, valid_password())
      assert authed.id == operator.id
    end

    test "rejects a wrong password" do
      operator = insert(:operator)
      assert {:error, :unauthorized} = Accounts.authenticate_operator(operator.email, "nope")
    end

    test "rejects an unknown email" do
      assert {:error, :unauthorized} =
               Accounts.authenticate_operator("ghost@nowhere.test", valid_password())
    end
  end

  describe "admins" do
    test "create_admin/1 then authenticate_admin/2" do
      assert {:ok, admin} =
               Accounts.create_admin(%{email: "root@missiva.test", password: "supersecret123"})

      assert {:ok, authed} = Accounts.authenticate_admin(admin.email, "supersecret123")
      assert authed.id == admin.id
      assert {:error, :unauthorized} = Accounts.authenticate_admin(admin.email, "wrong")
    end
  end

  describe "api keys" do
    setup do
      %{tenant: insert(:tenant)}
    end

    test "create_api_key/2 returns the plaintext token once and stores only its hash", %{
      tenant: tenant
    } do
      assert {:ok, %ApiKey{} = key} = Accounts.create_api_key(tenant, %{name: "prod"})

      assert key.token
      assert String.starts_with?(key.token, "mva_")
      assert key.key_hash == ApiKey.hash_token(key.token)
      assert key.key_prefix == String.slice(key.token, 0, 12)
      assert key.status == :active

      reloaded = Repo.get!(ApiKey, key.id)
      assert is_nil(reloaded.token)
      assert reloaded.key_hash == key.key_hash
    end

    test "verify_api_key/1 resolves an active key on an active tenant", %{tenant: tenant} do
      {:ok, key} = Accounts.create_api_key(tenant, %{name: "prod"})

      assert {:ok, verified} = Accounts.verify_api_key(key.token)
      assert verified.id == key.id
      assert verified.tenant.id == tenant.id
    end

    test "verify_api_key/1 rejects a revoked key", %{tenant: tenant} do
      {:ok, key} = Accounts.create_api_key(tenant, %{name: "prod"})
      {:ok, _revoked} = Accounts.revoke_api_key(key)

      assert {:error, :unauthorized} = Accounts.verify_api_key(key.token)
    end

    test "verify_api_key/1 rejects a key whose tenant is suspended", %{tenant: tenant} do
      {:ok, key} = Accounts.create_api_key(tenant, %{name: "prod"})
      tenant |> Tenant.changeset(%{status: :suspended}) |> Repo.update!()

      assert {:error, :unauthorized} = Accounts.verify_api_key(key.token)
    end

    test "verify_api_key/1 rejects an unknown token" do
      assert {:error, :unauthorized} = Accounts.verify_api_key("mva_does-not-exist")
    end

    test "get_api_key/2 is scoped to the tenant", %{tenant: tenant} do
      {:ok, key} = Accounts.create_api_key(tenant, %{name: "prod"})
      other_tenant = insert(:tenant)

      assert {:ok, found} = Accounts.get_api_key(tenant, key.id)
      assert found.id == key.id
      assert {:error, :not_found} = Accounts.get_api_key(other_tenant, key.id)
    end

    test "list_api_keys/1 returns only the tenant's keys", %{tenant: tenant} do
      {:ok, key} = Accounts.create_api_key(tenant, %{name: "prod"})
      _other = insert(:api_key)

      assert [listed] = Accounts.list_api_keys(tenant)
      assert listed.id == key.id
    end
  end
end
