defmodule Missiva.Channels.Adapter do
  @moduledoc """
  The channel-agnostic seam for provider callbacks. Each channel resolves to an
  adapter that authenticates an inbound provider request and normalizes its
  payload into a delivery receipt, an inbound message, or nothing.

  Concrete per-provider adapters (real signature verification and payload
  parsing) are introduced with each channel; the generic adapter is the default.
  """

  alias Missiva.Channels.ChannelConfig

  @type parsed ::
          {:dlr, %{provider_message_id: String.t(), status: atom(), raw_status: String.t()}}
          | {:inbound, map()}
          | :ignore

  @callback verify(Plug.Conn.t(), ChannelConfig.t()) :: :ok | {:error, :unauthorized}
  @callback parse(Plug.Conn.t()) :: parsed()

  @spec resolve(atom()) :: module()
  def resolve(channel) do
    :missiva
    |> Application.get_env(:channel_adapters, %{})
    |> Map.get(channel, Missiva.Channels.Adapters.Generic)
  end
end
