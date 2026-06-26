defmodule Missiva.Repo.Migrations.CreateProviderCredentials do
  use Ecto.Migration

  def change do
    create table(:provider_credentials, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :channel, :string, null: false
      add :name, :string, null: false
      add :credentials, :binary, null: false
      add :status, :string, null: false, default: "active"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:provider_credentials, [:channel],
             where: "status = 'active'",
             name: :provider_credentials_one_active_per_channel
           )
  end
end
