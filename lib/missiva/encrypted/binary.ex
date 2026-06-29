defmodule Missiva.Encrypted.Binary do
  @moduledoc """
  Ecto type that encrypts a string at rest via `Missiva.Vault`.
  """

  use Cloak.Ecto.Binary, vault: Missiva.Vault
end
