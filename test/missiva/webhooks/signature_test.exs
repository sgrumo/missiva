defmodule Missiva.Webhooks.SignatureTest do
  use ExUnit.Case, async: true

  alias Missiva.Webhooks.Signature

  test "produces t=<unix>,v1=<hmac-sha256 of t.body>" do
    secret = "whsec_test"
    timestamp = 1_700_000_000
    body = ~s({"hello":"world"})

    expected =
      :hmac
      |> :crypto.mac(:sha256, secret, "#{timestamp}.#{body}")
      |> Base.encode16(case: :lower)

    assert Signature.sign(secret, timestamp, body) == "t=#{timestamp},v1=#{expected}"
  end

  test "the signature changes with the secret" do
    assert Signature.sign("a", 1, "body") != Signature.sign("b", 1, "body")
  end
end
