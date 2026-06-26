defmodule Missiva.Encrypted.Map do
  @moduledoc """
  Ecto type that encrypts a map at rest via `Missiva.Vault`.
  """

  use Cloak.Ecto.Map, vault: Missiva.Vault
end
