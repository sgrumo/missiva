defmodule MissivaWeb.CacheBodyReader do
  @moduledoc """
  A `Plug.Parsers` body reader that keeps the raw request body on the conn so
  webhook receivers can verify signatures over the exact bytes that were sent.
  """

  @spec read_body(Plug.Conn.t(), keyword()) ::
          {:ok, binary(), Plug.Conn.t()} | {:more, binary(), Plug.Conn.t()}
  def read_body(conn, opts) do
    case Plug.Conn.read_body(conn, opts) do
      {:ok, body, conn} -> {:ok, body, cache(conn, body)}
      {:more, body, conn} -> {:more, body, cache(conn, body)}
    end
  end

  @spec raw_body(Plug.Conn.t()) :: binary()
  def raw_body(conn) do
    conn.assigns |> Map.get(:raw_body, []) |> Enum.reverse() |> IO.iodata_to_binary()
  end

  defp cache(conn, body) do
    update_in(conn.assigns[:raw_body], &[body | &1 || []])
  end
end
