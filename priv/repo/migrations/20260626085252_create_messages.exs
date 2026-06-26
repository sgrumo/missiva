defmodule Missiva.Repo.Migrations.CreateMessages do
  use Ecto.Migration

  def change do
    create table(:messages, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :api_key_id, references(:api_keys, type: :binary_id, on_delete: :nilify_all)
      add :channel, :string, null: false
      add :status, :string, null: false, default: "queued"
      add :masked_recipient, :string, null: false
      add :provider_message_id, :string
      add :idempotency_key, :string
      add :failure_reason, :string

      timestamps(type: :utc_datetime)
    end

    create unique_index(:messages, [:tenant_id, :idempotency_key],
             where: "idempotency_key IS NOT NULL",
             name: :messages_tenant_id_idempotency_key_index
           )

    create index(:messages, [:tenant_id, :inserted_at])
    create index(:messages, [:provider_message_id])
  end
end
