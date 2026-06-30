defmodule MissivaWeb.DevPlaygroundLive do
  @moduledoc false

  use MissivaWeb, :live_view

  alias Missiva.Accounts
  alias Missiva.Channels
  alias Missiva.Webhooks
  alias Missiva.Webhooks.Signature

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Playground",
       env: nil,
       sent: [],
       forwards: [],
       log: []
     )}
  end

  @impl true
  def handle_event("provision", _params, socket) do
    n = System.unique_integer([:positive])

    {:ok, %{tenant: tenant}} =
      Accounts.register_tenant(
        %{name: "Playground #{n}"},
        %{email: "playground+#{n}@example.com", password: "playground-password"}
      )

    {:ok, api_key} = Accounts.create_api_key(tenant, %{name: "playground"})
    {:ok, config} = Channels.create_channel_config(tenant, %{channel: :sms})
    {:ok, telegram_config} = Channels.create_channel_config(tenant, %{channel: :telegram})
    ensure_providers()

    sink_id = Base.url_encode64(:crypto.strong_rand_bytes(8), padding: false)
    sink_url = MissivaWeb.Endpoint.url() <> "/dev/sink/" <> sink_id
    {:ok, webhook} = Webhooks.create_webhook(tenant, %{type: :inbound, url: sink_url})

    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Missiva.PubSub, "playground_sink:" <> sink_id)

    env = %{
      tenant: tenant,
      api_token: api_key.token,
      inbound_token: config.inbound_token,
      telegram_inbound_token: telegram_config.inbound_token,
      channel: config.channel,
      rate_limit_per_minute: config.rate_limit_per_minute,
      rate_limit_burst: config.rate_limit_burst,
      webhook_secret: webhook.secret,
      sink_url: sink_url
    }

    {:noreply, assign(socket, env: env, sent: [], forwards: [])}
  end

  def handle_event("send", params, %{assigns: %{env: env}} = socket) do
    headers = [auth(env)] ++ idempotency(params["idempotency_key"])

    body =
      %{channel: params["channel"], recipient: params["recipient"]}
      |> put_content(params["channel"], params["simulate"])
      |> put_fallback(params)

    {status, resp} = api(:post, "/api/messages", headers, body)

    sent =
      case resp do
        %{"data" => data} -> [Map.put(data, "provider_message_id", nil) | socket.assigns.sent]
        _ -> socket.assigns.sent
      end

    {:noreply, socket |> assign(sent: dedup(sent)) |> log("POST /api/messages", status, resp)}
  end

  def handle_event("status", %{"id" => id}, %{assigns: %{env: env}} = socket) do
    {status, resp} = api(:get, "/api/messages/#{id}", [auth(env)], nil)
    {:noreply, socket |> refresh_row(resp) |> log("GET /api/messages/#{short(id)}", status, resp)}
  end

  def handle_event("rate_limit", params, %{assigns: %{env: env}} = socket) do
    {:ok, config} = Channels.fetch_channel_config(env.tenant, env.channel)

    attrs = %{
      rate_limit_per_minute: parse_int(params["per_minute"]),
      rate_limit_burst: parse_int(params["burst"])
    }

    case Channels.update_channel_config(config, attrs) do
      {:ok, updated} ->
        env = %{
          env
          | rate_limit_per_minute: updated.rate_limit_per_minute,
            rate_limit_burst: updated.rate_limit_burst
        }

        {:noreply, socket |> assign(env: env) |> log("set rate limit", :ok, attrs)}

      {:error, _reason, errors} ->
        {:noreply, log(socket, "set rate limit", :error, errors)}
    end
  end

  def handle_event("dlr", params, %{assigns: %{env: env}} = socket) do
    body = %{
      event: "dlr",
      provider_message_id: params["provider_message_id"],
      status: params["status"]
    }

    {status, resp} = api(:post, "/api/webhooks/#{env.inbound_token}", [], body)
    {:noreply, log(socket, "POST /api/webhooks (dlr)", status, resp)}
  end

  def handle_event("inbound", params, %{assigns: %{env: env}} = socket) do
    body = %{event: "inbound", from: params["from"], text: params["text"]}
    {status, resp} = api(:post, "/api/webhooks/#{env.inbound_token}", [], body)
    {:noreply, log(socket, "POST /api/webhooks (inbound)", status, resp)}
  end

  def handle_event("telegram_inbound", params, %{assigns: %{env: env}} = socket) do
    body = %{
      update_id: System.unique_integer([:positive]),
      message: %{
        message_id: System.unique_integer([:positive]),
        chat: %{id: params["chat_id"]},
        text: params["text"],
        date: System.system_time(:second)
      }
    }

    headers = [{"x-telegram-bot-api-secret-token", token(params["secret"], env)}]
    {status, resp} = api(:post, "/api/webhooks/#{env.telegram_inbound_token}", headers, body)
    {:noreply, log(socket, "POST /api/webhooks (telegram)", status, resp)}
  end

  @impl true
  def handle_info({:forward, raw_body, signature}, %{assigns: %{env: env}} = socket) do
    forward = %{
      payload: decode(raw_body),
      signature: signature,
      verified: verify(env.webhook_secret, signature, raw_body)
    }

    {:noreply, assign(socket, forwards: [forward | socket.assigns.forwards])}
  end

  defp api(method, path, headers, body) do
    opts = [
      method: method,
      url: MissivaWeb.Endpoint.url() <> path,
      headers: headers,
      retry: false
    ]

    opts = if body, do: Keyword.put(opts, :json, body), else: opts

    case Req.request(opts) do
      {:ok, resp} -> {resp.status, resp.body}
      {:error, error} -> {:error, inspect(error)}
    end
  end

  defp put_content(body, "telegram", simulate)
       when simulate in ~w(transient permanent not_permitted),
       do: Map.put(body, :content, %{"text" => simulate})

  defp put_content(body, "telegram", _simulate),
    do: Map.put(body, :content, %{"text" => "hello from the playground"})

  defp put_content(body, _channel, simulate)
       when simulate in ~w(transient permanent not_permitted),
       do: Map.put(body, :content, %{"simulate" => simulate})

  defp put_content(body, _channel, _simulate), do: body

  defp put_fallback(body, %{"fallback_channel" => channel, "fallback_recipient" => recipient})
       when channel != "" and recipient != "" do
    Map.put(body, :fallback, [%{channel: channel, recipient: recipient}])
  end

  defp put_fallback(body, _params), do: body

  defp token(secret, env) when secret in [nil, ""], do: env.telegram_inbound_token
  defp token(secret, _env), do: secret

  defp auth(env), do: {"authorization", "Bearer " <> env.api_token}
  defp idempotency(nil), do: []
  defp idempotency(""), do: []
  defp idempotency(key), do: [{"idempotency-key", key}]

  defp verify(_secret, nil, _body), do: false

  defp verify(secret, signature, body) do
    case String.split(signature, ",") do
      ["t=" <> timestamp, "v1=" <> _] ->
        case Integer.parse(timestamp) do
          {ts, ""} -> Signature.sign(secret, ts, body) == signature
          _ -> false
        end

      _ ->
        false
    end
  end

  defp decode(""), do: %{}

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, map} -> map
      _ -> %{raw: body}
    end
  end

  defp log(socket, label, status, body) do
    entry = %{label: label, status: status, body: pretty(body)}
    assign(socket, log: Enum.take([entry | socket.assigns.log], 20))
  end

  defp pretty(body) when is_map(body), do: Jason.encode!(body, pretty: true)
  defp pretty(body), do: inspect(body)

  defp dedup(sent), do: Enum.uniq_by(sent, & &1["id"])
  defp short(id), do: String.slice(id, 0, 8)

  defp parse_int(value) when value in [nil, ""], do: nil

  defp parse_int(value) do
    case Integer.parse(value) do
      {n, _} -> n
      :error -> nil
    end
  end

  defp refresh_row(socket, %{"data" => %{"id" => id} = data}) do
    sent =
      Enum.map(socket.assigns.sent, fn
        %{"id" => ^id} = m ->
          Map.merge(m, %{
            "status" => data["status"],
            "provider_message_id" => data["provider_message_id"]
          })

        m ->
          m
      end)

    assign(socket, sent: sent)
  end

  defp refresh_row(socket, _resp), do: socket

  defp ensure_providers do
    for channel <- Channels.channel_types(),
        match?({:error, :not_found}, Channels.fetch_active_provider(channel)) do
      Channels.create_provider_credential(%{
        channel: channel,
        name: "playground",
        credentials: provider_credentials(channel)
      })
    end

    :ok
  end

  defp provider_credentials(:telegram), do: %{"bot_token" => "playground-fake-bot-token"}
  defp provider_credentials(_channel), do: %{"provider" => "loopback"}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-5xl p-6 space-y-8">
      <header class="flex items-center justify-between">
        <h1 class="text-2xl font-semibold">Missiva playground</h1>
        <button phx-click="provision" class="rounded bg-zinc-900 px-4 py-2 text-white">
          Provision test tenant + key
        </button>
      </header>

      <p :if={is_nil(@env)} class="text-zinc-500">
        Provision a throwaway tenant to get an API key, an inbound token, and a wired inbound webhook.
      </p>

      <div :if={@env} class="space-y-8">
        <section class="rounded border p-4 text-sm font-mono space-y-1 bg-zinc-50">
          <div><span class="text-zinc-500">tenant</span> {@env.tenant.name}</div>
          <div><span class="text-zinc-500">api token</span> {@env.api_token}</div>
          <div><span class="text-zinc-500">inbound token</span> {@env.inbound_token}</div>
          <div>
            <span class="text-zinc-500">telegram inbound token</span> {@env.telegram_inbound_token}
          </div>
          <div><span class="text-zinc-500">inbound webhook → sink</span> {@env.sink_url}</div>
          <div>
            <span class="text-zinc-500">rate limit</span>
            {@env.rate_limit_per_minute || "unlimited"}/min · burst {@env.rate_limit_burst || "—"}
          </div>
        </section>

        <section class="rounded border p-4 space-y-3">
          <h2 class="font-semibold">Rate limit ({@env.channel})</h2>
          <form phx-submit="rate_limit" class="flex flex-wrap gap-2 items-end">
            <input
              name="per_minute"
              value={@env.rate_limit_per_minute}
              placeholder="per minute (blank = unlimited)"
              class="border rounded px-2 py-1"
            />
            <input
              name="burst"
              value={@env.rate_limit_burst}
              placeholder="burst"
              class="border rounded px-2 py-1"
            />
            <button class="rounded bg-zinc-700 px-3 py-1 text-white">set rate limit</button>
          </form>
          <p class="text-xs text-zinc-500">
            Send a burst beyond the limit and the excess is throttled (snoozed), then trickles in —
            hit "refresh status" to watch queued messages flip to sent.
          </p>
        </section>

        <section class="rounded border p-4 space-y-3">
          <h2 class="font-semibold">Send a message</h2>
          <form phx-submit="send" class="space-y-2">
            <div class="flex flex-wrap gap-2 items-end">
              <select name="channel" class="border rounded px-2 py-1">
                <option :for={c <- Channels.channel_types()} value={c}>{c}</option>
              </select>
              <input name="recipient" placeholder="+391234567812" class="border rounded px-2 py-1" />
              <select name="simulate" class="border rounded px-2 py-1">
                <option value="">deliver (default)</option>
                <option value="transient">simulate transient failure</option>
                <option value="permanent">simulate permanent failure</option>
                <option value="not_permitted">simulate not permitted</option>
              </select>
              <input
                name="idempotency_key"
                placeholder="Idempotency-Key (optional)"
                class="border rounded px-2 py-1"
              />
            </div>
            <div class="flex flex-wrap gap-2 items-end">
              <span class="text-xs text-zinc-500 self-center">fallback →</span>
              <select name="fallback_channel" class="border rounded px-2 py-1">
                <option value="">no fallback</option>
                <option :for={c <- Channels.channel_types()} value={c}>{c}</option>
              </select>
              <input
                name="fallback_recipient"
                placeholder="fallback recipient"
                class="border rounded px-2 py-1"
              />
              <button class="rounded bg-blue-600 px-3 py-1 text-white">POST /messages</button>
            </div>
          </form>
          <p class="text-xs text-zinc-500">
            Pick a "simulate failure" outcome to watch dispatch fall over to the fallback channel —
            refresh status to see the channel and event history change.
          </p>
        </section>

        <section class="rounded border p-4 space-y-3">
          <h2 class="font-semibold">Messages</h2>
          <p :if={@sent == []} class="text-zinc-500 text-sm">Nothing sent yet.</p>
          <table :if={@sent != []} class="w-full text-sm">
            <tbody>
              <tr :for={m <- @sent} class="border-t">
                <td class="font-mono py-1">{short(m["id"])}</td>
                <td>{m["status"]}</td>
                <td class="font-mono text-zinc-500">{m["provider_message_id"]}</td>
                <td class="text-right space-x-2">
                  <button phx-click="status" phx-value-id={m["id"]} class="text-blue-600">
                    refresh status
                  </button>
                </td>
              </tr>
            </tbody>
          </table>
        </section>

        <section class="grid grid-cols-2 gap-4">
          <div class="rounded border p-4 space-y-3">
            <h2 class="font-semibold">Simulate DLR (provider → us)</h2>
            <form phx-submit="dlr" class="space-y-2">
              <input
                name="provider_message_id"
                placeholder="prov-..."
                class="border rounded px-2 py-1 w-full"
              />
              <select name="status" class="border rounded px-2 py-1 w-full">
                <option :for={s <- Missiva.Messaging.Status.values()} value={s}>{s}</option>
              </select>
              <button class="rounded bg-green-700 px-3 py-1 text-white">POST /webhooks (dlr)</button>
            </form>
          </div>

          <div class="rounded border p-4 space-y-3">
            <h2 class="font-semibold">Simulate inbound (provider → us → tenant)</h2>
            <form phx-submit="inbound" class="space-y-2">
              <input name="from" placeholder="+391112223334" class="border rounded px-2 py-1 w-full" />
              <input name="text" placeholder="message text" class="border rounded px-2 py-1 w-full" />
              <button class="rounded bg-green-700 px-3 py-1 text-white">
                POST /webhooks (inbound)
              </button>
            </form>
          </div>
        </section>

        <section class="rounded border p-4 space-y-3">
          <h2 class="font-semibold">Simulate Telegram inbound (Bot API → us → tenant)</h2>
          <form phx-submit="telegram_inbound" class="flex flex-wrap gap-2 items-end">
            <input name="chat_id" placeholder="chat_id e.g. 12345" class="border rounded px-2 py-1" />
            <input name="text" placeholder="message text" class="border rounded px-2 py-1" />
            <input
              name="secret"
              placeholder="secret-token (blank = valid)"
              class="border rounded px-2 py-1"
            />
            <button class="rounded bg-sky-700 px-3 py-1 text-white">POST /webhooks (telegram)</button>
          </form>
          <p class="text-xs text-zinc-500">
            Posts a real Telegram <code>Update</code>
            with the <code>X-Telegram-Bot-Api-Secret-Token</code>
            header — blank uses the valid token (parsed + forwarded to the sink below);
            a wrong value exercises the 401 verification failure.
          </p>
        </section>

        <section class="rounded border p-4 space-y-3">
          <h2 class="font-semibold">Forwards received at sink</h2>
          <p :if={@forwards == []} class="text-zinc-500 text-sm">No forwards yet.</p>
          <div :for={f <- @forwards} class="border-t pt-2 text-sm">
            <div>
              signature
              <span class={if f.verified, do: "text-green-700", else: "text-red-700"}>
                {if f.verified, do: "verified ✓", else: "invalid ✗"}
              </span>
              <span class="font-mono text-xs text-zinc-500">{f.signature}</span>
            </div>
            <pre class="bg-zinc-50 p-2 overflow-x-auto text-xs">{Jason.encode!(f.payload, pretty: true)}</pre>
          </div>
        </section>

        <section class="rounded border p-4 space-y-3">
          <h2 class="font-semibold">API log</h2>
          <div :for={e <- @log} class="border-t pt-2 text-sm">
            <div>
              <span class="font-mono">{e.label}</span> → <span class="font-semibold">{e.status}</span>
            </div>
            <pre class="bg-zinc-50 p-2 overflow-x-auto text-xs">{e.body}</pre>
          </div>
        </section>
      </div>
    </div>
    """
  end
end
