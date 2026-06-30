# Missiva — Flow Diagrams

> Living flow reference. Each flow is a Mermaid diagram grounded in the actual code paths.
> **§1–6 are built** (including §2d async dispatch + rate limiting + fallback chain, Steps 2.1–2.3).
> **§7.3 is planned** (Step 2.4) and marked as such — add new flows here as they are developed.
> Companion: `docs/TECHNICAL.md` (what's built), `docs/PLAN.md` (next steps).

---

## 0. System context

```mermaid
flowchart LR
  subgraph external["External actors"]
    Tenant["Tenant client<br/>(API key)"]
    Provider["Channel provider<br/>(WhatsApp/SMS/Email/Telegram)"]
    TenantHook["Tenant inbound<br/>webhook endpoint"]
  end

  subgraph web["lib/missiva_web"]
    Router["Router + pipelines<br/>:api / :browser / :authenticated"]
    Auth["Plugs.Auth<br/>(API-key bearer)"]
    MsgCtrl["MessageController"]
    HookCtrl["WebhookController"]
    Fallback["FallbackController"]
    Playground["DevPlaygroundLive<br/>(dev only)"]
  end

  subgraph core["lib/missiva (contexts)"]
    Accounts["Accounts"]
    Channels["Channels<br/>+ Adapter seam"]
    Messaging["Messaging"]
    Webhooks["Webhooks<br/>+ Signature"]
  end

  DB[("PostgreSQL<br/>(Cloak-encrypted<br/>secrets at rest)")]

  Tenant -->|"POST /api/messages<br/>GET /api/messages/:id"| Router
  Provider -->|"POST /api/webhooks/:token"| Router
  Router --> Auth --> MsgCtrl
  Router --> HookCtrl
  MsgCtrl --> Messaging
  HookCtrl --> Channels
  HookCtrl --> Messaging
  HookCtrl --> Webhooks
  Auth --> Accounts
  MsgCtrl -.errors.-> Fallback
  HookCtrl -.errors.-> Fallback
  Webhooks -->|"signed POST"| TenantHook
  Accounts --> DB
  Channels --> DB
  Messaging --> DB
  Webhooks --> DB
  Playground -.drives real HTTP.-> Router
```

---

## 1. API-key authentication (`MissivaWeb.Plugs.Auth`)

```mermaid
sequenceDiagram
  autonumber
  participant C as Client
  participant P as Plugs.Auth
  participant A as Accounts
  participant DB as Repo

  C->>P: request + Authorization: Bearer <token>
  alt header missing or not "Bearer ..."
    P-->>C: 401 Unauthorized (halt)
  else bearer token present
    P->>A: verify_api_key(token)
    A->>DB: active key whose tenant is active (preload tenant)
    alt no match (unknown / revoked / suspended tenant)
      A-->>P: {:error, :unauthorized}
      P-->>C: 401 Unauthorized (halt)
    else match
      A-->>P: {:ok, api_key}
      P->>A: touch_api_key(api_key)
      A->>DB: update last_used_at
      P->>P: assign :current_tenant, :current_api_key
      P-->>C: continue to controller
    end
  end
```

---

## 2. Send a message — `POST /api/messages`

```mermaid
sequenceDiagram
  autonumber
  participant C as Client
  participant Ctrl as MessageController.create
  participant M as Messaging.create_message
  participant DB as Repo

  C->>Ctrl: POST /api/messages {channel, recipient, content?, fallback?[]} + optional Idempotency-Key
  Ctrl->>Ctrl: build atom-keyed attrs (tenant + api_key from assigns)
  Ctrl->>M: create_message(tenant, api_key, attrs)
  M->>DB: fetch_by_idempotency(tenant, key)
  alt idempotency key matches existing message (replay)
    DB-->>M: existing message
    M-->>Ctrl: {:ok, message}
    Ctrl-->>C: 202 Accepted + original %{data: ...}
  else new message
    M->>DB: Multi: insert Message + insert queued DeliveryEvent
    alt unique-constraint race on idempotency_key
      M->>DB: re-fetch existing by key
      M-->>Ctrl: {:ok, existing}
      Ctrl-->>C: 202 Accepted + %{data: ...}
    else inserted
      DB-->>M: message (status queued)
      M-->>Ctrl: {:ok, message}
      Ctrl-->>C: 202 Accepted + %{data: ...} (recipient masked, never raw)
    end
  end
  Note over Ctrl,M: missing recipient / unknown channel -> 422 via FallbackController
  Note over M: validate chain (cap → 422); same Multi also Oban.insert(DispatchWorker, encrypted %{chain,cursor}) — see §2d
```

---

## 2d. Async dispatch (Step 2.1) — `Missiva.Messaging.DispatchWorker`

```mermaid
sequenceDiagram
  autonumber
  participant Q as Oban (dispatch queue)
  participant Wk as DispatchWorker
  participant M as Messaging
  participant Ch as Channels
  participant S as Sender (Loopback default)
  participant Prov as Provider

  Q->>Wk: perform(job{message_id, channel, encrypted payload})
  Wk->>M: fetch_message(message_id)
  alt missing
    M-->>Wk: {:error, :not_found}
    Wk-->>Q: {:cancel, :message_not_found}
  else already terminal (not :queued)
    Wk-->>Q: :ok (idempotent no-op)
  else queued
    Wk->>Ch: dispatch_limit(tenant_id, channel)
    alt over rate limit (RateLimiter.take denies)
      Wk-->>Q: {:snooze, secs} — backpressure, retry later (emit :throttled)
    else under limit / unlimited
    Wk->>Wk: decrypt payload -> chain + step[cursor]
    Wk->>Ch: fetch_active_provider(channel)
    alt provider found
      Wk->>S: send(%Outbound{recipient, content, credentials})
      S->>Prov: provider call
      alt {:ok, provider_message_id}
        S-->>Wk: provider_message_id
        Wk->>M: record_event(:sent, provider_message_id)
      else {:error, :transient, r} (retries remain)
        Wk-->>Q: {:error, r} (retry w/ backoff)
      end
    end
    opt channel exhausted (permanent / not_permitted / no provider / transient last attempt)
      alt next step exists AND cursor+1 < cap
        alt next step new_message?
          Wk->>M: fork_to_fallback (old :failed, insert linked new message, enqueue cursor+1)
        else same id
          Wk->>M: advance_to_fallback (record :failed[old chan], move to next, enqueue cursor+1)
        end
        Wk-->>Q: :ok
      else chain/cap exhausted
        Wk->>M: record_event(:failed)
        Wk-->>Q: {:cancel, r}
      end
    end
    end
  end
```

---

## 3. Get status — `GET /api/messages/:id`

```mermaid
sequenceDiagram
  autonumber
  participant C as Client
  participant Ctrl as MessageController.show
  participant M as Messaging.get_message
  participant DB as Repo

  C->>Ctrl: GET /api/messages/:id
  Ctrl->>M: get_message(current_tenant, id)
  alt id not a valid UUID
    M-->>Ctrl: {:error, :not_found}
  else valid UUID
    M->>DB: message where id + tenant_id, preload events (occurred_at asc)
    alt none (unknown or other tenant)
      DB-->>M: nil
      M-->>Ctrl: {:error, :not_found}
    else found
      DB-->>M: message + ordered events
      M-->>Ctrl: {:ok, message}
    end
  end
  alt {:ok, message}
    Ctrl-->>C: 200 %{data: {... , events:[{status, occurred_at}]}}
  else {:error, :not_found}
    Ctrl-->>C: 404 via FallbackController
  end
```

---

## 4. Inbound webhook ingestion — `POST /api/webhooks/:token` (routing)

```mermaid
flowchart TD
  Start["POST /api/webhooks/:token<br/>(public, no API key)"] --> Resolve["Channels.fetch_channel_config_by_inbound_token(token)"]
  Resolve -->|"not found / disabled / suspended"| R404["404 Not Found"]
  Resolve -->|"{:ok, config}"| Adapter["Adapter.resolve(config.channel)"]
  Adapter --> Verify["adapter.verify(conn, config)"]
  Verify -->|"{:error, :unauthorized}"| R401["401 Unauthorized"]
  Verify -->|":ok"| Parse["adapter.parse(conn)"]
  Parse -->|"{:dlr, ...}"| DLR["DLR handling<br/>(see §5)"]
  Parse -->|"{:inbound, normalized}"| Inbound["Inbound forward<br/>(see §6)"]
  Parse -->|":ignore"| Noop["no-op"]
  DLR --> R204["204 No Content"]
  Inbound --> R204
  Noop --> R204
```

---

## 5. Delivery receipt (DLR) handling

```mermaid
sequenceDiagram
  autonumber
  participant Prov as Provider
  participant Ctrl as WebhookController.ingest
  participant Ad as Channel Adapter
  participant M as Messaging
  participant DB as Repo

  Prov->>Ctrl: POST /api/webhooks/:token (delivery receipt)
  Ctrl->>Ad: parse(conn)
  Ad-->>Ctrl: {:dlr, %{provider_message_id, status, raw_status}}
  Ctrl->>M: get_message_by_provider_id(provider_message_id)
  alt not found
    M-->>Ctrl: {:error, :not_found}
    Note over Ctrl: no-op (unknown receipt)
  else found
    M-->>Ctrl: {:ok, message}
    alt message.tenant_id != config.tenant_id
      Note over Ctrl: no-op (cross-tenant guard)
    else tenant matches
      Ctrl->>M: record_event(message, %{status, provider_raw_status})
      M->>DB: Multi: insert DeliveryEvent + advance Message.status
    end
  end
  Ctrl-->>Prov: 204 No Content
```

---

## 6. Inbound message forward + signing (us → tenant)

```mermaid
sequenceDiagram
  autonumber
  participant Prov as Provider
  participant Ctrl as WebhookController.ingest
  participant Ad as Channel Adapter
  participant W as Webhooks
  participant Sig as Webhooks.Signature
  participant Hook as Tenant webhook

  Prov->>Ctrl: POST /api/webhooks/:token (inbound message)
  Ctrl->>Ad: parse(conn)
  Ad-->>Ctrl: {:inbound, normalized}
  Ctrl->>W: fetch_webhook(tenant, :inbound)
  alt no webhook configured
    W-->>Ctrl: {:error, :not_found}
    Note over Ctrl: no-op
  else webhook found
    W-->>Ctrl: {:ok, webhook}
    Ctrl->>W: deliver(webhook, %{channel, message: normalized}, now)
    alt webhook disabled
      Note over W: no-op
    else enabled
      W->>Sig: sign(secret, t, body) = HMAC-SHA256("t.body")
      Sig-->>W: "t=<unix>,v1=<hex>"
      W->>Hook: POST body + header missiva-signature (Req, retry:false)
      Hook-->>W: 2xx (best-effort; non-2xx/error logged, not retried)
    end
  end
  Ctrl-->>Prov: 204 No Content
```

---

## 6b. Message status lifecycle (`Missiva.Messaging.Status`)

```mermaid
stateDiagram-v2
  [*] --> queued: create_message
  queued --> sent: record_event (dispatched)
  sent --> delivered: record_event (DLR)
  delivered --> read: record_event (DLR)
  queued --> failed: record_event
  sent --> failed: record_event
  delivered --> failed: record_event
  read --> [*]
  failed --> [*]
  queued --> queued: fallback (advance_to_fallback — :failed event for old channel, re-queue on next)
```

> A fallback (§2d / §5b.5) records a `:failed` `DeliveryEvent` for the channel that was exhausted
> while moving the **message** back to `:queued` on the next channel (same id), or forking a new
> linked message. The message reaches terminal `:failed` only when the chain / depth cap is spent.

---

## 6c. Dev test playground (dev only)

```mermaid
sequenceDiagram
  autonumber
  participant U as Developer
  participant LV as DevPlaygroundLive
  participant Ctx as Contexts (Accounts/Channels/Webhooks)
  participant API as Own HTTP API (Req)
  participant Sink as DevSinkController
  participant PS as PubSub

  U->>LV: click "Provision"
  LV->>Ctx: register_tenant + create_api_key + channel_config + webhook(url = /dev/sink/:id)
  LV->>PS: subscribe "playground_sink:<id>"
  Note over LV: shows api token, inbound token, sink url

  U->>LV: Send / Status / DLR / Inbound
  LV->>API: real HTTP (Bearer api token / webhook token)
  API-->>LV: status + JSON (shown in log)

  Note over LV,API: "simulate dispatch" sets provider_message_id via record_event (real dispatch is Step 2)

  API->>Sink: (inbound) signed forward POST /dev/sink/:id
  Sink->>PS: broadcast {raw_body, signature}
  PS-->>LV: handle_info -> verify signature, render payload
```

---

## 7. Planned flows (Step 2.4/3 — NOT yet built)

> Shapes per `docs/PLAN.md` / `docs/DESIDERATA.md`; details (queue lib, rate-limit algorithm,
> per-provider adapters) are still open (OPEN-8). Diagrams are intent, not implementation.

### 7.1 Async dispatch + rate limiting — ✅ BUILT (Steps 2.1–2.2), see §2d
Implemented with Oban + the `Sender` seam (loopback default). Raw recipient/content travel
**Cloak-encrypted** in the job payload, not as plaintext args. Rate-limit / backpressure (OPEN-2)
is the Hammer token-bucket gate + `{:snooze}` shown in §2d.

### 7.2 Fallback chain — ✅ BUILT (Step 2.3), see §2d
Ordered chain in the encrypted payload; a hard failure / not-permitted / exhausted-retries falls
over to the next step. `new_message: false` reuses the same id (`advance_to_fallback`),
`new_message: true` forks a linked message (`fork_to_fallback`). Depth is capped by
`:fallback_max_depth` (the superadmin-set cap; UI in Step 3). The "channel permits same id" choice
is currently the per-step `new_message` flag; a per-provider capability that *forces* it arrives
with concrete adapters (2.4 / OPEN-8).

### 7.3 Provider signature verification (planned, fills the `verify/2` seam — FR-IN-4)

```mermaid
flowchart TD
  In["POST /api/webhooks/:token"] --> Raw["read exact bytes<br/>(CacheBodyReader.raw_body)"]
  Raw --> Cred["Channels.fetch_active_provider(channel)"]
  Cred --> HMAC["adapter.verify: recompute provider HMAC<br/>over raw body w/ provider secret"]
  HMAC -->|mismatch| R401["401 Unauthorized"]
  HMAC -->|match| Parse["adapter.parse -> dlr / inbound / ignore (§5/§6)"]
```
