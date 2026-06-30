defmodule Missiva.Channels.Sender do
  @moduledoc """
  The channel-agnostic seam for outbound dispatch. Each channel resolves to a
  sender that turns a canonical `Outbound` message into a provider call and
  reports back a provider message id, a transient failure (retry), or a
  permanent failure (give up).

  Concrete per-provider senders are introduced with each channel; the loopback
  sender is the default and stands in for a real provider in dev and tests.
  """

  alias Missiva.Channels.Sender.Outbound

  @type result ::
          {:ok, %{provider_message_id: String.t()}}
          | {:error, :transient, term()}
          | {:error, :permanent, term()}
          | {:error, :not_permitted, term()}

  @callback send(Outbound.t()) :: result()

  @spec resolve(atom()) :: module()
  def resolve(channel) do
    :missiva
    |> Application.get_env(:channel_senders, %{})
    |> Map.get(channel, Missiva.Channels.Senders.Loopback)
  end
end
