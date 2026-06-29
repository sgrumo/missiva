defmodule MissivaWeb.MessageControllerTest do
  use MissivaWeb.ConnCase, async: true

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

  test "requires authentication" do
    conn =
      build_conn()
      |> put_req_header("accept", "application/json")
      |> post(~p"/api/messages", %{channel: "sms", recipient: "+391234567812"})

    assert json_response(conn, 401)
  end
end
