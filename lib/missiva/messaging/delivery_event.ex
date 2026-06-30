defmodule Missiva.Messaging.DeliveryEvent do
  @moduledoc """
  A normalized, timestamped status transition for a message.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "delivery_events" do
    field :status, Ecto.Enum, values: Missiva.Messaging.Status.values()
    field :channel, Ecto.Enum, values: Missiva.Channels.Type.values()
    field :provider_raw_status, :string
    field :occurred_at, :utc_datetime

    belongs_to :message, Missiva.Messaging.Message

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(delivery_event, attrs) do
    delivery_event
    |> cast(attrs, [:status, :channel, :provider_raw_status, :occurred_at])
    |> validate_required([:status, :occurred_at])
  end
end
