defmodule MissivaWeb.MessageJSON do
  alias Missiva.Messaging.DeliveryEvent
  alias Missiva.Messaging.Message

  @spec show(map()) :: map()
  def show(%{message: %Message{} = message}) do
    %{data: data(message)}
  end

  @spec status(map()) :: map()
  def status(%{message: %Message{} = message}) do
    events = Enum.map(message.delivery_events, &event/1)

    data =
      message
      |> data()
      |> Map.put(:events, events)
      |> Map.put(:fallback_to_id, fallback_to_id(message))

    %{data: data}
  end

  defp data(%Message{} = message) do
    %{
      id: message.id,
      channel: message.channel,
      status: message.status,
      masked_recipient: message.masked_recipient,
      provider_message_id: message.provider_message_id,
      idempotency_key: message.idempotency_key,
      fallback_of_id: message.fallback_of_id,
      inserted_at: message.inserted_at,
      updated_at: message.updated_at
    }
  end

  defp event(%DeliveryEvent{} = event) do
    %{status: event.status, channel: event.channel, occurred_at: event.occurred_at}
  end

  defp fallback_to_id(%Message{fallback_to: %Message{id: id}}), do: id
  defp fallback_to_id(_message), do: nil
end
