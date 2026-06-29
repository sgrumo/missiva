defmodule Missiva.Repo.Migrations.AddInboundTokenToChannelConfigs do
  use Ecto.Migration

  def change do
    alter table(:channel_configs) do
      add :inbound_token_hash, :string
      add :inbound_token_prefix, :string
    end

    create unique_index(:channel_configs, [:inbound_token_hash])
  end
end
