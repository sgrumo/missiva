defmodule Missiva.Channels.Senders.Loopback do
  @moduledoc """
  Default sender. Stands in for a real provider: it mints a fake provider
  message id and reports success. The outcome can be steered through the
  message content (`"simulate" => "transient" | "permanent"`) so the dev
  playground and tests can exercise every dispatch branch without a provider.
  """

  @behaviour Missiva.Channels.Sender

  alias Missiva.Channels.Sender.Outbound

  @impl true
  def send(%Outbound{content: %{"simulate" => "transient"}}) do
    {:error, :transient, :simulated_transient_failure}
  end

  def send(%Outbound{content: %{"simulate" => "permanent"}}) do
    {:error, :permanent, :simulated_permanent_failure}
  end

  def send(%Outbound{content: %{"simulate" => "not_permitted"}}) do
    {:error, :not_permitted, :simulated_not_permitted}
  end

  def send(%Outbound{}) do
    {:ok, %{provider_message_id: provider_message_id()}}
  end

  defp provider_message_id do
    "loop_" <> Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
  end
end
