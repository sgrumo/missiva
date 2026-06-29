defmodule Missiva.Repo.Migrations.ReshapeChannelConfigRateLimit do
  use Ecto.Migration

  def change do
    rename table(:channel_configs), :rate_limit, to: :rate_limit_per_minute

    alter table(:channel_configs) do
      add :rate_limit_burst, :integer
    end
  end
end
