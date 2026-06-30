defmodule MissivaWeb.Dev.TelegramFake do
  @moduledoc false

  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    {:ok, body, conn} = read_body(conn)
    text = body |> Jason.decode!() |> Map.get("text")
    {status, payload} = response(text)

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(status, Jason.encode!(payload))
  end

  defp response("transient") do
    {429, %{ok: false, error_code: 429, description: "Too Many Requests"}}
  end

  defp response("permanent") do
    {400, %{ok: false, error_code: 400, description: "Bad Request: simulated permanent failure"}}
  end

  defp response("not_permitted") do
    {403, %{ok: false, error_code: 403, description: "Forbidden: bot was blocked by the user"}}
  end

  defp response(_text) do
    {200, %{ok: true, result: %{message_id: System.unique_integer([:positive])}}}
  end
end
