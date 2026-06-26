defmodule Missiva.Vault do
  @moduledoc """
  Cloak vault holding the ciphers used to encrypt sensitive data at rest.
  """

  use Cloak.Vault, otp_app: :missiva
end
