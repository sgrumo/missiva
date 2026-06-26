defmodule Missiva.Messaging.RecipientMask do
  @moduledoc """
  Derives a display-safe masked recipient from a raw recipient. The platform
  never stores the full recipient (blind-relay design); only this mask is kept.
  """

  @dot "•"

  @spec mask(atom(), String.t()) :: String.t()
  def mask(:email, recipient), do: mask_email(recipient)
  def mask(_channel, recipient), do: mask_phone(recipient)

  defp mask_email(recipient) do
    case String.split(recipient, "@", parts: 2) do
      [local, domain] when local != "" and domain != "" ->
        String.first(local) <> String.duplicate(@dot, 3) <> "@" <> domain

      _ ->
        String.duplicate(@dot, 3)
    end
  end

  defp mask_phone(recipient) do
    length = String.length(recipient)
    prefix_size = if String.starts_with?(recipient, "+"), do: 3, else: 2

    if length <= prefix_size + 2 do
      String.duplicate(@dot, length)
    else
      prefix = String.slice(recipient, 0, prefix_size)
      suffix = String.slice(recipient, -2, 2)
      prefix <> String.duplicate(@dot, length - prefix_size - 2) <> suffix
    end
  end
end
