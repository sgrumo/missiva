defmodule Missiva.Accounts.Tenant do
  @moduledoc """
  A tenant: the top-level isolation boundary. Created via self-signup.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "tenants" do
    field :name, :string
    field :status, Ecto.Enum, values: [:active, :suspended], default: :active

    has_one :operator, Missiva.Accounts.Operator
    has_many :api_keys, Missiva.Accounts.ApiKey
    has_many :channel_configs, Missiva.Channels.ChannelConfig
    has_many :messages, Missiva.Messaging.Message
    has_many :webhooks, Missiva.Webhooks.Webhook

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(tenant, attrs) do
    tenant
    |> cast(attrs, [:name, :status])
    |> validate_required([:name])
  end
end
