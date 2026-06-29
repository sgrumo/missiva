defmodule Missiva.Channels.ChannelConfig do
  @moduledoc """
  A tenant's configuration for a channel it is allowed to use: enablement,
  rate limit, and channel-specific settings. Holds no provider credentials.

  Carries the inbound token a provider's callback URL embeds to route a
  callback back to this tenant + channel. Only its SHA-256 hash and a display
  prefix are persisted; the plaintext is shown once at creation or rotation.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @token_prefix "whin_"

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "channel_configs" do
    field :channel, Ecto.Enum, values: Missiva.Channels.Type.values()
    field :enabled, :boolean, default: true
    field :rate_limit_per_minute, :integer
    field :rate_limit_burst, :integer
    field :settings, :map, default: %{}
    field :inbound_token, :string, virtual: true, redact: true
    field :inbound_token_hash, :string, redact: true
    field :inbound_token_prefix, :string

    belongs_to :tenant, Missiva.Accounts.Tenant

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(channel_config, attrs) do
    channel_config
    |> cast(attrs, [:channel, :enabled, :rate_limit_per_minute, :rate_limit_burst, :settings])
    |> validate_required([:channel])
    |> validate_number(:rate_limit_per_minute, greater_than: 0)
    |> validate_number(:rate_limit_burst, greater_than: 0)
    |> maybe_put_token()
    |> unique_constraint(:channel, name: :channel_configs_tenant_id_channel_index)
  end

  @spec rotate_inbound_token_changeset(t()) :: Ecto.Changeset.t()
  def rotate_inbound_token_changeset(channel_config) do
    put_token(change(channel_config))
  end

  @spec hash_token(String.t()) :: String.t()
  def hash_token(token), do: Base.encode16(:crypto.hash(:sha256, token), case: :lower)

  defp maybe_put_token(changeset) do
    case get_field(changeset, :inbound_token_hash) do
      nil -> put_token(changeset)
      _ -> changeset
    end
  end

  defp put_token(changeset) do
    token = @token_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)

    changeset
    |> put_change(:inbound_token, token)
    |> put_change(:inbound_token_hash, hash_token(token))
    |> put_change(:inbound_token_prefix, String.slice(token, 0, 13))
  end
end
