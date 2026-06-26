defmodule Missiva.Factory do
  use ExMachina.Ecto, repo: Missiva.Repo

  # Define factories here as you add schemas. Example:
  #
  # def user_factory do
  #   %Missiva.Accounts.User{
  #     email: sequence(:email, &"user#{&1}@example.com"),
  #     name: "Test User"
  #   }
  # end
end
