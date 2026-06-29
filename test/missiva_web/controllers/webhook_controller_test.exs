defmodule MissivaWeb.WebhookControllerTest do
  use MissivaWeb.ConnCase, async: true

  alias Missiva.Messaging
  alias Missiva.Messaging.Message
  alias Missiva.Repo

  setup %{conn: conn} do
    config = insert(:channel_config)

    conn =
      conn
      |> put_req_header("accept", "application/json")
      |> put_req_header("content-type", "application/json")

    {:ok, conn: conn, config: config}
  end

  defp ingest(conn, token, payload) do
    post(conn, ~p"/api/webhooks/#{token}", Jason.encode!(payload))
  end

  defp dispatched(config, provider_message_id) do
    api_key = insert(:api_key, tenant: config.tenant)

    {:ok, message} =
      Messaging.create_message(config.tenant, api_key, %{
        channel: :sms,
        recipient: "+391234567812"
      })

    {:ok, message} =
      Messaging.record_event(message, %{status: :sent, provider_message_id: provider_message_id})

    message
  end

  test "returns 404 for an unknown token", %{conn: conn} do
    conn = ingest(conn, "whin_unknown", %{event: "dlr"})

    assert json_response(conn, 404)
  end

  describe "delivery receipts" do
    test "advances the matching message's status", %{conn: conn, config: config} do
      message = dispatched(config, "prov-1")

      conn =
        ingest(conn, config.inbound_token, %{
          event: "dlr",
          provider_message_id: "prov-1",
          status: "delivered"
        })

      assert response(conn, 204)
      assert Repo.get!(Message, message.id).status == :delivered
    end

    test "ignores a receipt for another tenant's message", %{conn: conn, config: config} do
      other = insert(:api_key)

      {:ok, message} =
        Messaging.create_message(other.tenant, other, %{channel: :sms, recipient: "+391234567812"})

      {:ok, message} =
        Messaging.record_event(message, %{status: :sent, provider_message_id: "prov-x"})

      conn =
        ingest(conn, config.inbound_token, %{
          event: "dlr",
          provider_message_id: "prov-x",
          status: "delivered"
        })

      assert response(conn, 204)
      assert Repo.get!(Message, message.id).status == :sent
    end
  end

  describe "inbound messages" do
    test "forwards a signed payload to the tenant's webhook", %{conn: conn, config: config} do
      webhook = insert(:webhook, tenant: config.tenant, type: :inbound)

      Req.Test.stub(Missiva.Webhooks, fn plug_conn ->
        {:ok, body, plug_conn} = Plug.Conn.read_body(plug_conn)
        [signature] = Plug.Conn.get_req_header(plug_conn, "missiva-signature")
        send(self(), {:forwarded, body, signature})
        Req.Test.json(plug_conn, %{ok: true})
      end)

      conn =
        ingest(conn, config.inbound_token, %{
          event: "inbound",
          from: "+391112223334",
          text: "ciao"
        })

      assert response(conn, 204)
      assert_received {:forwarded, body, signature}

      ["t=" <> timestamp, "v1=" <> v1] = String.split(signature, ",")

      expected =
        :hmac
        |> :crypto.mac(:sha256, webhook.secret, "#{timestamp}." <> body)
        |> Base.encode16(case: :lower)

      assert v1 == expected

      decoded = Jason.decode!(body)
      assert decoded["channel"] == "sms"
      assert decoded["message"]["text"] == "ciao"
      assert decoded["message"]["from"] == "+391112223334"
    end

    test "is a no-op when the tenant has no inbound webhook", %{conn: conn, config: config} do
      conn = ingest(conn, config.inbound_token, %{event: "inbound", text: "hi"})

      assert response(conn, 204)
    end
  end

  test "ignores an unrecognized payload", %{conn: conn, config: config} do
    conn = ingest(conn, config.inbound_token, %{noise: true})

    assert response(conn, 204)
  end
end
