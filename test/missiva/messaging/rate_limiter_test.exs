defmodule Missiva.Messaging.RateLimiterTest do
  use ExUnit.Case, async: true

  alias Missiva.Messaging.RateLimiter

  defp key, do: {Ecto.UUID.generate(), :sms}

  test "allows up to the burst, then denies with a retry-after" do
    k = key()

    assert :ok = RateLimiter.take(k, 1, 2)
    assert :ok = RateLimiter.take(k, 1, 2)
    assert {:error, :rate_limited, retry_after} = RateLimiter.take(k, 1, 2)
    assert retry_after >= 1
  end

  test "separate keys have independent buckets" do
    assert :ok = RateLimiter.take(key(), 1, 1)
    assert :ok = RateLimiter.take(key(), 1, 1)
  end

  test "burst defaults to the per-minute rate's worth of capacity" do
    k = key()

    assert :ok = RateLimiter.take(k, 1, 1)
    assert {:error, :rate_limited, _} = RateLimiter.take(k, 1, 1)
  end
end
