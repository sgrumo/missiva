defmodule Missiva.Channels.Adapters.TelegramTest do
  use ExUnit.Case, async: true

  alias Missiva.Channels.Adapters.Telegram
  alias Missiva.Channels.ChannelConfig

  @token "whin_secret"

  defp config, do: %ChannelConfig{inbound_token_hash: ChannelConfig.hash_token(@token)}

  defp conn(headers), do: %Plug.Conn{req_headers: headers}

  describe "verify/2" do
    test "accepts a matching secret-token header" do
      assert :ok =
               Telegram.verify(
                 conn([{"x-telegram-bot-api-secret-token", @token}]),
                 config()
               )
    end

    test "rejects a mismatched secret-token header" do
      assert {:error, :unauthorized} =
               Telegram.verify(
                 conn([{"x-telegram-bot-api-secret-token", "wrong"}]),
                 config()
               )
    end

    test "rejects a missing secret-token header" do
      assert {:error, :unauthorized} = Telegram.verify(conn([]), config())
    end
  end

  describe "parse/1" do
    test "normalizes a message update into an inbound message" do
      message = %{
        "message_id" => 42,
        "chat" => %{"id" => 12_345},
        "text" => "ciao"
      }

      assert {:inbound, normalized} =
               Telegram.parse(%Plug.Conn{body_params: %{"message" => message}})

      assert normalized["from"] == "12345"
      assert normalized["text"] == "ciao"
      assert normalized["provider_message_id"] == "42"
      assert normalized["raw"] == message
    end

    test "ignores updates that are not messages" do
      assert :ignore =
               Telegram.parse(%Plug.Conn{body_params: %{"edited_message" => %{"text" => "x"}}})

      assert :ignore = Telegram.parse(%Plug.Conn{body_params: %{}})
    end
  end
end
