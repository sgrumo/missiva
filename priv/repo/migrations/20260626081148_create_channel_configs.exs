defmodule Missiva.Repo.Migrations.CreateChannelConfigs do
  use Ecto.Migration

  def change do
    create table(:channel_configs, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :tenant_id, references(:tenants, type: :binary_id, on_delete: :delete_all), null: false
      add :channel, :string, null: false
      add :enabled, :boolean, null: false, default: true
      add :rate_limit, :integer
      add :settings, :map, null: false, default: %{}

      timestamps(type: :utc_datetime)
    end

    create unique_index(:channel_configs, [:tenant_id, :channel])
  end
end
