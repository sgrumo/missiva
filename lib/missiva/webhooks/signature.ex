defmodule Missiva.Webhooks.Signature do
  @moduledoc """
  Signs outbound deliveries so tenants can verify a callback came from us.
  The header value is `t=<unix>,v1=<hex>` where the HMAC-SHA256 is taken over
  `"<t>.<body>"` keyed by the webhook secret. The timestamp lets tenants reject
  replays outside an acceptance window.
  """

  @header "missiva-signature"

  @spec header() :: String.t()
  def header, do: @header

  @spec sign(String.t(), integer(), iodata()) :: String.t()
  def sign(secret, timestamp, body) do
    mac =
      :hmac
      |> :crypto.mac(:sha256, secret, "#{timestamp}." <> IO.iodata_to_binary(body))
      |> Base.encode16(case: :lower)

    "t=#{timestamp},v1=#{mac}"
  end
end
