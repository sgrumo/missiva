defmodule MissivaWeb.MessageControllerTest do
  use MissivaWeb.ConnCase, async: true
  use Oban.Testing, repo: Missiva.Repo

  alias Missiva.Messaging
  alias Missiva.Messaging.DispatchWorker
  alias Missiva.Messaging.Message
  alias Missiva.Repo

  describe "POST /api/messages" do
    setup %{conn: conn} do
      api_key = insert(:api_key)

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> authenticate(api_key)

      {:ok, conn: conn, api_key: api_key}
    end

    test "accepts a message and returns masked metadata", %{conn: conn} do
      conn = post(conn, ~p"/api/messages", %{channel: "sms", recipient: "+391234567812"})

      assert %{"data" => data} = json_response(conn, 202)
      assert data["id"]
      assert data["channel"] == "sms"
      assert data["status"] == "queued"
      assert data["masked_recipient"] == "+39••••••••12"
      refute Map.has_key?(data, "recipient")

      assert_enqueued(worker: DispatchWorker, args: %{"message_id" => data["id"]})
    end

    test "rejects a message without a recipient", %{conn: conn} do
      conn = post(conn, ~p"/api/messages", %{channel: "sms"})

      assert json_response(conn, 422)
    end

    test "rejects an unknown channel", %{conn: conn} do
      conn =
        post(conn, ~p"/api/messages", %{channel: "carrier_pigeon", recipient: "+391234567812"})

      assert json_response(conn, 422)
    end

    test "accepts a fallback chain", %{conn: conn} do
      conn =
        post(conn, ~p"/api/messages", %{
          channel: "whatsapp",
          recipient: "+391234567812",
          fallback: [%{"channel" => "sms", "recipient" => "+391234567812"}]
        })

      assert %{"data" => data} = json_response(conn, 202)
      assert data["channel"] == "whatsapp"
      assert_enqueued(worker: DispatchWorker, args: %{"message_id" => data["id"]})
    end

    test "rejects a fallback chain deeper than the cap", %{conn: conn} do
      fallback = for c <- ~w(sms email telegram), do: %{"channel" => c, "recipient" => "+391"}

      conn =
        post(conn, ~p"/api/messages", %{
          channel: "whatsapp",
          recipient: "+391234567812",
          fallback: fallback
        })

      assert json_response(conn, 422)
    end

    test "replays the original message for a repeated Idempotency-Key", %{api_key: api_key} do
      body = %{channel: "sms", recipient: "+391234567812"}

      send = fn ->
        build_conn()
        |> put_req_header("accept", "application/json")
        |> authenticate(api_key)
        |> put_req_header("idempotency-key", "dup-1")
        |> post(~p"/api/messages", body)
      end

      first = json_response(send.(), 202)
      second = json_response(send.(), 202)

      assert first["data"]["id"] == second["data"]["id"]
      assert Repo.aggregate(Message, :count) == 1
    end
  end

  describe "GET /api/messages/:id" do
    setup %{conn: conn} do
      api_key = insert(:api_key)

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> authenticate(api_key)

      {:ok, conn: conn, api_key: api_key}
    end

    test "returns the current status and the ordered event history", %{
      conn: conn,
      api_key: api_key
    } do
      {:ok, message} =
        Messaging.create_message(api_key.tenant, api_key, %{
          channel: :sms,
          recipient: "+391234567812"
        })

      {:ok, message} =
        Messaging.record_event(message, %{status: :sent, provider_message_id: "prov-1"})

      conn = get(conn, ~p"/api/messages/#{message.id}")

      assert %{"data" => data} = json_response(conn, 200)
      assert data["id"] == message.id
      assert data["status"] == "sent"
      assert data["provider_message_id"] == "prov-1"
      assert Enum.map(data["events"], & &1["status"]) == ["queued", "sent"]

      assert Enum.all?(
               data["events"],
               &(&1["occurred_at"] && not Map.has_key?(&1, "provider_raw_status"))
             )
    end

    test "returns 404 for another tenant's message", %{conn: conn} do
      other = insert(:api_key)

      {:ok, message} =
        Messaging.create_message(other.tenant, other, %{channel: :sms, recipient: "+391234567812"})

      conn = get(conn, ~p"/api/messages/#{message.id}")

      assert json_response(conn, 404)
    end

    test "returns 404 for an unknown id", %{conn: conn} do
      conn = get(conn, ~p"/api/messages/#{Ecto.UUID.generate()}")

      assert json_response(conn, 404)
    end
  end

  test "requires authentication" do
    conn =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> post(~p"/api/messages", %{channel: "sms", recipient: "+391234567812"})

    assert json_response(conn, 401)
  end
end
