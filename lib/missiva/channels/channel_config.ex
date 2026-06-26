defmodule Missiva.Channels.ChannelConfig do
  @moduledoc """
  A tenant's configuration for a channel it is allowed to use: enablement,
  rate limit, and channel-specific settings. Holds no provider credentials.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "channel_configs" do
    field :channel, Ecto.Enum, values: Missiva.Channels.Type.values()
    field :enabled, :boolean, default: true
    field :rate_limit, :integer
    field :settings, :map, default: %{}

    belongs_to :tenant, Missiva.Accounts.Tenant

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(channel_config, attrs) do
    channel_config
    |> cast(attrs, [:channel, :enabled, :rate_limit, :settings])
    |> validate_required([:channel])
    |> validate_number(:rate_limit, greater_than: 0)
    |> unique_constraint(:channel, name: :channel_configs_tenant_id_channel_index)
  end
end
