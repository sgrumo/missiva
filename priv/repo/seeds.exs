# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# Inside the script, you can read and write to any of your
# repositories directly:
#
#     Missiva.Repo.insert!(%Missiva.SomeSchema{})
#
# We recommend using the bang functions (`insert!`, `update!`
# and so on) as they will fail if something goes wrong.

alias Missiva.Accounts
alias Missiva.Accounts.Admin
alias Missiva.Repo

superadmin_email = System.get_env("SUPERADMIN_EMAIL") || "admin@missiva.local"
superadmin_password = System.get_env("SUPERADMIN_PASSWORD") || "change-me-please-123"

case Repo.get_by(Admin, email: superadmin_email) do
  nil ->
    {:ok, _admin} =
      Accounts.create_admin(%{email: superadmin_email, password: superadmin_password})

    IO.puts("Seeded superadmin: #{superadmin_email}")

  %Admin{} ->
    IO.puts("Superadmin already exists: #{superadmin_email}")
end
