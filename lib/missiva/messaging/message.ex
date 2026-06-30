defmodule Missiva.Messaging.Message do
  @moduledoc """
  An outbound message's metadata. Holds no content and no full recipient — only
  a masked recipient and the unified delivery status (blind-relay design).
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "messages" do
    field :channel, Ecto.Enum, values: Missiva.Channels.Type.values()
    field :status, Ecto.Enum, values: Missiva.Messaging.Status.values(), default: :queued
    field :recipient, :string, virtual: true, redact: true
    field :masked_recipient, :string
    field :provider_message_id, :string
    field :idempotency_key, :string
    field :failure_reason, :string

    belongs_to :tenant, Missiva.Accounts.Tenant
    belongs_to :api_key, Missiva.Accounts.ApiKey
    belongs_to :fallback_of, Missiva.Messaging.Message
    has_one :fallback_to, Missiva.Messaging.Message, foreign_key: :fallback_of_id
    has_many :delivery_events, Missiva.Messaging.DeliveryEvent

    timestamps(type: :utc_datetime)
  end

  @spec create_changeset(t(), map()) :: Ecto.Changeset.t()
  def create_changeset(message, attrs) do
    message
    |> cast(attrs, [:channel, :recipient, :idempotency_key])
    |> validate_required([:channel, :recipient])
    |> put_masked_recipient()
    |> validate_required([:masked_recipient])
    |> unique_constraint(:idempotency_key, name: :messages_tenant_id_idempotency_key_index)
  end

  @spec status_changeset(t(), map()) :: Ecto.Changeset.t()
  def status_changeset(message, attrs) do
    message
    |> cast(attrs, [:status, :provider_message_id, :failure_reason])
    |> validate_required([:status])
  end

  @spec fallback_changeset(t(), map()) :: Ecto.Changeset.t()
  def fallback_changeset(message, attrs) do
    message
    |> cast(attrs, [:channel, :recipient])
    |> put_change(:status, :queued)
    |> put_change(:provider_message_id, nil)
    |> validate_required([:channel, :recipient])
    |> put_masked_recipient()
    |> validate_required([:masked_recipient])
  end

  defp put_masked_recipient(
         %Ecto.Changeset{valid?: true, changes: %{recipient: recipient}} = changeset
       ) do
    channel = get_field(changeset, :channel)

    put_change(
      changeset,
      :masked_recipient,
      Missiva.Messaging.RecipientMask.mask(channel, recipient)
    )
  end

  defp put_masked_recipient(changeset), do: changeset
end
