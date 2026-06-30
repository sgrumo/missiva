defmodule Missiva.Repo.Migrations.AddChannelToDeliveryEvents do
  use Ecto.Migration

  def change do
    alter table(:delivery_events) do
      add :channel, :string
    end
  end
end
