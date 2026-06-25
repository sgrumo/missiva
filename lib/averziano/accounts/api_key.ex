defmodule Averziano.Accounts.ApiKey do
  @moduledoc """
  Authenticates messaging-API calls for a tenant. The plaintext token is shown
  once at creation; only its SHA-256 hash and a display prefix are persisted.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @token_prefix "mva_"

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "api_keys" do
    field :name, :string
    field :token, :string, virtual: true, redact: true
    field :key_hash, :string, redact: true
    field :key_prefix, :string
    field :status, Ecto.Enum, values: [:active, :revoked], default: :active
    field :last_used_at, :utc_datetime
    field :revoked_at, :utc_datetime

    belongs_to :tenant, Averziano.Accounts.Tenant

    timestamps(type: :utc_datetime)
  end

  @spec create_changeset(t(), map()) :: Ecto.Changeset.t()
  def create_changeset(api_key, attrs) do
    api_key
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> put_token()
  end

  @spec revoke_changeset(t()) :: Ecto.Changeset.t()
  def revoke_changeset(api_key) do
    change(api_key,
      status: :revoked,
      revoked_at: DateTime.truncate(DateTime.utc_now(), :second)
    )
  end

  @spec hash_token(String.t()) :: String.t()
  def hash_token(token), do: Base.encode16(:crypto.hash(:sha256, token), case: :lower)

  defp put_token(%Ecto.Changeset{valid?: true} = changeset) do
    token = @token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    changeset
    |> put_change(:token, token)
    |> put_change(:key_hash, hash_token(token))
    |> put_change(:key_prefix, String.slice(token, 0, 12))
  end

  defp put_token(changeset), do: changeset
end
