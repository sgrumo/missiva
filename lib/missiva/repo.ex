defmodule Missiva.Repo do
  use Ecto.Repo,
    otp_app: :missiva,
    adapter: Ecto.Adapters.Postgres
end
