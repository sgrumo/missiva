defmodule Missiva.Repo.Migrations.AddFallbackOfToMessages do
  use Ecto.Migration

  def change do
    alter table(:messages) do
      add :fallback_of_id, references(:messages, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:messages, [:fallback_of_id])
  end
end
