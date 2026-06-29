defmodule Missiva.Channels.Sender.Outbound do
  @moduledoc """
  A canonical outbound message handed to a channel sender. Built transiently for
  a single dispatch and never persisted — it carries the raw recipient, content,
  and provider credentials a sender needs to reach the provider.
  """

  @type t :: %__MODULE__{
          message_id: binary(),
          channel: atom(),
          recipient: String.t(),
          content: map() | nil,
          credentials: map()
        }

  @enforce_keys [:message_id, :channel, :recipient, :credentials]
  defstruct [:message_id, :channel, :recipient, :content, :credentials]
end
