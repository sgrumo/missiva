defmodule MissivaWeb.MessageJSON do
  alias Missiva.Messaging.Message

  @spec show(map()) :: map()
  def show(%{message: %Message{} = message}) do
    %{data: data(message)}
  end

  defp data(%Message{} = message) do
    %{
      id: message.id,
      channel: message.channel,
      status: message.status,
      masked_recipient: message.masked_recipient,
      provider_message_id: message.provider_message_id,
      idempotency_key: message.idempotency_key,
      inserted_at: message.inserted_at,
      updated_at: message.updated_at
    }
  end
end
