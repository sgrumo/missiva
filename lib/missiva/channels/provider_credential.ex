defmodule Missiva.Channels.ProviderCredential do
  @moduledoc """
  Platform-owned credentials for reaching a channel's provider. Encrypted at rest.
  Not tenant-scoped: the platform operates the underlying provider accounts.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "provider_credentials" do
    field :channel, Ecto.Enum, values: Missiva.Channels.Type.values()
    field :name, :string
    field :credentials, Missiva.Encrypted.Map, redact: true
    field :status, Ecto.Enum, values: [:active, :disabled], default: :active

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(provider_credential, attrs) do
    provider_credential
    |> cast(attrs, [:channel, :name, :credentials, :status])
    |> validate_required([:channel, :name, :credentials])
    |> unique_constraint(:channel, name: :provider_credentials_one_active_per_channel)
  end
end
