defmodule Missiva.Channels.Type do
  @moduledoc """
  The supported channel types — the single source of truth referenced by both
  the channel schemas and the `Missiva.Channels` context.
  """

  @values [:whatsapp, :sms, :email, :telegram]

  @spec values() :: [atom()]
  def values, do: @values
end
