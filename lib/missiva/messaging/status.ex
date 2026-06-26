defmodule Missiva.Messaging.Status do
  @moduledoc """
  The unified message delivery lifecycle — the single source of truth referenced
  by both `Message` and `DeliveryEvent`.
  """

  @values [:queued, :sent, :delivered, :read, :failed]

  @spec values() :: [atom()]
  def values, do: @values
end
