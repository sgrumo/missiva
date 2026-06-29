defmodule Missiva.Messaging.RateLimiter do
  @moduledoc """
  Per-(tenant, channel) outbound throughput limiter, backed by a Hammer token
  bucket over ETS.

  Hammer's token bucket refills `refill_rate` tokens per **second** and consumes
  integer tokens per hit. To express a per-**minute** rate with integer-only
  inputs, each message is worth `@units_per_message` (= 60) token-units: a refill
  rate of `per_minute` units/second yields `per_minute` messages per 60 seconds,
  a capacity of `burst * 60` units allows a burst of `burst` messages, and each
  send costs 60 units.
  """

  use Hammer, backend: :ets, algorithm: :token_bucket

  @units_per_message 60

  @spec take(term(), pos_integer(), pos_integer()) ::
          :ok | {:error, :rate_limited, pos_integer()}
  def take(key, per_minute, burst) do
    case hit(key, per_minute, burst * @units_per_message, @units_per_message) do
      {:allow, _level} -> :ok
      {:deny, retry_ms} -> {:error, :rate_limited, max(1, div(retry_ms, 1000))}
    end
  end
end
