defmodule Missiva.Channels.Adapters.Generic do
  @moduledoc """
  Default provider adapter. Authentication relies on the unguessable inbound
  token in the callback URL (no provider signature yet), and it understands a
  simple normalized envelope:

      {"event": "dlr", "provider_message_id": "...", "status": "delivered"}
      {"event": "inbound", "from": "...", "text": "...", ...}

  Concrete providers replace this with real signature verification and
  payload parsing.
  """

  @behaviour Missiva.Channels.Adapter

  alias Missiva.Messaging.Status

  @impl true
  def verify(_conn, _channel_config), do: :ok

  @impl true
  def parse(%Plug.Conn{body_params: %{"event" => "dlr"} = payload}) do
    case unified_status(payload["status"]) do
      nil ->
        :ignore

      status ->
        {:dlr,
         %{
           provider_message_id: payload["provider_message_id"],
           status: status,
           raw_status: payload["status"]
         }}
    end
  end

  def parse(%Plug.Conn{body_params: %{"event" => "inbound"} = payload}) do
    {:inbound, Map.delete(payload, "event")}
  end

  def parse(%Plug.Conn{}), do: :ignore

  defp unified_status(raw) when is_binary(raw) do
    Enum.find(Status.values(), &(to_string(&1) == raw))
  end

  defp unified_status(_raw), do: nil
end
