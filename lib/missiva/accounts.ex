defmodule Missiva.Accounts do
  @moduledoc """
  Identity and access: tenants, operators, the platform admin, and API keys.
  """

  import Ecto.Query

  alias Ecto.Multi
  alias Missiva.Accounts.Admin
  alias Missiva.Accounts.ApiKey
  alias Missiva.Accounts.Operator
  alias Missiva.Accounts.Tenant
  alias Missiva.Errors
  alias Missiva.Repo

  @spec register_tenant(map(), map()) ::
          {:ok, %{tenant: Tenant.t(), operator: Operator.t()}} | Errors.t(map())
  def register_tenant(tenant_attrs, operator_attrs) do
    Multi.new()
    |> Multi.insert(:tenant, Tenant.changeset(%Tenant{}, tenant_attrs))
    |> Multi.insert(:operator, fn %{tenant: tenant} ->
      tenant
      |> Ecto.build_assoc(:operator)
      |> Operator.registration_changeset(operator_attrs)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{tenant: tenant, operator: operator}} ->
        {:ok, %{tenant: tenant, operator: operator}}

      {:error, _step, %Ecto.Changeset{} = changeset, _changes} ->
        Errors.handle_changeset_error({:error, changeset})
    end
  end

  @spec authenticate_operator(String.t(), String.t()) ::
          {:ok, Operator.t()} | {:error, :unauthorized}
  def authenticate_operator(email, password)
      when is_binary(email) and is_binary(password) do
    operator = Repo.get_by(Operator, email: email)

    if operator && Argon2.verify_pass(password, operator.hashed_password) do
      {:ok, operator}
    else
      Argon2.no_user_verify()
      {:error, :unauthorized}
    end
  end

  @spec get_operator(binary()) :: {:ok, Operator.t()} | {:error, :not_found}
  def get_operator(id) do
    case Repo.get(Operator, id) do
      nil -> {:error, :not_found}
      operator -> {:ok, operator}
    end
  end

  @spec create_admin(map()) :: {:ok, Admin.t()} | Errors.t(map())
  def create_admin(attrs) do
    %Admin{}
    |> Admin.registration_changeset(attrs)
    |> Repo.insert()
    |> Errors.handle_changeset_error()
  end

  @spec authenticate_admin(String.t(), String.t()) :: {:ok, Admin.t()} | {:error, :unauthorized}
  def authenticate_admin(email, password)
      when is_binary(email) and is_binary(password) do
    admin = Repo.get_by(Admin, email: email)

    if admin && Argon2.verify_pass(password, admin.hashed_password) do
      {:ok, admin}
    else
      Argon2.no_user_verify()
      {:error, :unauthorized}
    end
  end

  @spec get_admin(binary()) :: {:ok, Admin.t()} | {:error, :not_found}
  def get_admin(id) do
    case Repo.get(Admin, id) do
      nil -> {:error, :not_found}
      admin -> {:ok, admin}
    end
  end

  @spec list_api_keys(Tenant.t()) :: [ApiKey.t()]
  def list_api_keys(%Tenant{id: tenant_id}) do
    ApiKey
    |> where([k], k.tenant_id == ^tenant_id)
    |> order_by([k], desc: k.inserted_at)
    |> Repo.all()
  end

  @spec create_api_key(Tenant.t(), map()) :: {:ok, ApiKey.t()} | Errors.t(map())
  def create_api_key(%Tenant{} = tenant, attrs) do
    tenant
    |> Ecto.build_assoc(:api_keys)
    |> ApiKey.create_changeset(attrs)
    |> Repo.insert()
    |> Errors.handle_changeset_error()
  end

  @spec get_api_key(Tenant.t(), binary()) :: {:ok, ApiKey.t()} | {:error, :not_found}
  def get_api_key(%Tenant{id: tenant_id}, id) do
    case Repo.get_by(ApiKey, id: id, tenant_id: tenant_id) do
      nil -> {:error, :not_found}
      api_key -> {:ok, api_key}
    end
  end

  @spec revoke_api_key(ApiKey.t()) :: {:ok, ApiKey.t()} | Errors.t(map())
  def revoke_api_key(%ApiKey{} = api_key) do
    api_key
    |> ApiKey.revoke_changeset()
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end

  @spec verify_api_key(String.t()) :: {:ok, ApiKey.t()} | {:error, :unauthorized}
  def verify_api_key(token) when is_binary(token) do
    hash = ApiKey.hash_token(token)

    ApiKey
    |> where([k], k.key_hash == ^hash and k.status == :active)
    |> join(:inner, [k], t in assoc(k, :tenant), on: t.status == :active)
    |> preload([k, t], tenant: t)
    |> Repo.one()
    |> case do
      nil -> {:error, :unauthorized}
      api_key -> {:ok, api_key}
    end
  end

  def verify_api_key(_token), do: {:error, :unauthorized}

  @spec touch_api_key(ApiKey.t()) :: {:ok, ApiKey.t()} | Errors.t(map())
  def touch_api_key(%ApiKey{} = api_key) do
    api_key
    |> Ecto.Changeset.change(last_used_at: DateTime.truncate(DateTime.utc_now(), :second))
    |> Repo.update()
    |> Errors.handle_changeset_error()
  end
end
