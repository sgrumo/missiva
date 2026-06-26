defmodule Missiva.Repo.Migrations.CreateDeliveryEvents do
  use Ecto.Migration

  def change do
    create table(:delivery_events, primary_key: false) do
      add :id, :binary_id, primary_key: true

      add :message_id, references(:messages, type: :binary_id, on_delete: :delete_all),
        null: false

      add :status, :string, null: false
      add :provider_raw_status, :string
      add :occurred_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create index(:delivery_events, [:message_id])
  end
end
