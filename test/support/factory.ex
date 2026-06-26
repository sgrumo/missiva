defmodule Missiva.Factory do
  use ExMachina.Ecto, repo: Missiva.Repo

  alias Missiva.Accounts.Admin
  alias Missiva.Accounts.ApiKey
  alias Missiva.Accounts.Operator
  alias Missiva.Accounts.Tenant

  @default_password "factory-password-123"

  @spec valid_password() :: String.t()
  def valid_password, do: @default_password

  @spec tenant_factory() :: Tenant.t()
  def tenant_factory do
    %Tenant{
      name: sequence(:tenant_name, &"Tenant #{&1}"),
      status: :active
    }
  end

  @spec operator_factory() :: Operator.t()
  def operator_factory do
    %Operator{
      email: sequence(:operator_email, &"operator#{&1}@example.com"),
      hashed_password: Argon2.hash_pwd_salt(@default_password),
      status: :active,
      tenant: build(:tenant)
    }
  end

  @spec admin_factory() :: Admin.t()
  def admin_factory do
    %Admin{
      email: sequence(:admin_email, &"admin#{&1}@example.com"),
      hashed_password: Argon2.hash_pwd_salt(@default_password)
    }
  end

  @spec api_key_factory() :: ApiKey.t()
  def api_key_factory do
    token = "mva_" <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    %ApiKey{
      name: sequence(:api_key_name, &"Key #{&1}"),
      key_hash: ApiKey.hash_token(token),
      key_prefix: String.slice(token, 0, 12),
      status: :active,
      tenant: build(:tenant)
    }
  end
end
