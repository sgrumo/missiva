defmodule Missiva.Webhooks.Webhook do
  @moduledoc """
  A tenant callback target. Holds the shared secret used to sign deliveries,
  encrypted at rest. One per type per tenant.
  """

  use Ecto.Schema

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @secret_prefix "whsec_"

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "webhooks" do
    field :type, Ecto.Enum, values: [:inbound]
    field :url, :string
    field :secret, Missiva.Encrypted.Binary, redact: true
    field :enabled, :boolean, default: true

    belongs_to :tenant, Missiva.Accounts.Tenant

    timestamps(type: :utc_datetime)
  end

  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(webhook, attrs) do
    webhook
    |> cast(attrs, [:type, :url, :enabled])
    |> validate_required([:type, :url])
    |> validate_format(:url, ~r{^https?://}, message: "must be a valid http(s) URL")
    |> maybe_put_secret()
    |> unique_constraint(:type, name: :webhooks_tenant_id_type_index)
  end

  @spec rotate_secret_changeset(t()) :: Ecto.Changeset.t()
  def rotate_secret_changeset(webhook) do
    change(webhook, secret: generate_secret())
  end

  defp maybe_put_secret(changeset) do
    case get_field(changeset, :secret) do
      nil -> put_change(changeset, :secret, generate_secret())
      _ -> changeset
    end
  end

  defp generate_secret do
    @secret_prefix <> Base.url_encode64(:crypto.strong_rand_bytes(32), padding: false)
  end
end
