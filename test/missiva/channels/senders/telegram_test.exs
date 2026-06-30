defmodule Missiva.Channels.Senders.TelegramTest do
  use ExUnit.Case, async: true

  alias Missiva.Channels.Sender.Outbound
  alias Missiva.Channels.Senders.Telegram

  defp outbound(content \\ %{"text" => "ciao"}) do
    %Outbound{
      message_id: "m-1",
      channel: :telegram,
      recipient: "12345",
      content: content,
      credentials: %{"bot_token" => "secret-token"}
    }
  end

  defp stub(fun), do: Req.Test.stub(Telegram, fun)

  test "sends the text to sendMessage and returns the provider message id" do
    stub(fn conn ->
      assert conn.method == "POST"
      assert conn.request_path == "/botsecret-token/sendMessage"
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert %{"chat_id" => "12345", "text" => "ciao"} = Jason.decode!(body)
      Req.Test.json(conn, %{ok: true, result: %{message_id: 987}})
    end)

    assert {:ok, %{provider_message_id: "987"}} = Telegram.send(outbound())
  end

  test "passes parse_mode through when present" do
    stub(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      assert %{"parse_mode" => "MarkdownV2"} = Jason.decode!(body)
      Req.Test.json(conn, %{ok: true, result: %{message_id: 1}})
    end)

    assert {:ok, _} = Telegram.send(outbound(%{"text" => "*hi*", "parse_mode" => "MarkdownV2"}))
  end

  test "maps 403 to not_permitted so dispatch can fall over" do
    stub(fn conn ->
      conn
      |> Plug.Conn.put_status(403)
      |> Req.Test.json(%{ok: false, error_code: 403, description: "bot was blocked by the user"})
    end)

    assert {:error, :not_permitted, "bot was blocked by the user"} = Telegram.send(outbound())
  end

  test "maps 429 to a transient failure" do
    stub(fn conn ->
      conn
      |> Plug.Conn.put_status(429)
      |> Req.Test.json(%{ok: false, error_code: 429, description: "Too Many Requests"})
    end)

    assert {:error, :transient, "Too Many Requests"} = Telegram.send(outbound())
  end

  test "maps a 5xx to a transient failure" do
    stub(fn conn ->
      conn
      |> Plug.Conn.put_status(502)
      |> Req.Test.json(%{ok: false, description: "Bad Gateway"})
    end)

    assert {:error, :transient, "Bad Gateway"} = Telegram.send(outbound())
  end

  test "maps other 4xx errors to permanent failures" do
    stub(fn conn ->
      conn
      |> Plug.Conn.put_status(400)
      |> Req.Test.json(%{ok: false, error_code: 400, description: "Bad Request: chat not found"})
    end)

    assert {:error, :permanent, "Bad Request: chat not found"} = Telegram.send(outbound())
  end

  test "maps a transport error to a transient failure" do
    stub(fn conn -> Req.Test.transport_error(conn, :econnrefused) end)

    assert {:error, :transient, _reason} = Telegram.send(outbound())
  end

  test "fails permanently when the bot token is missing" do
    assert {:error, :permanent, :missing_bot_token} =
             Telegram.send(%{outbound() | credentials: %{}})
  end
end
