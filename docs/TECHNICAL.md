# Missiva — Technical Reference (as built)

> Snapshot of **what is implemented today**, for review. Companion docs:
> `docs/DESIDERATA.md` (requirements), `docs/PLAN.md` (handoff / next steps),
> `TODO.md` (deferred placeholders). All work is in the working tree — **nothing committed yet**.
> State: data model + **Step 1 (REST API + webhook plumbing)** + **Step 2.1 (async dispatch
> spine)** + **Step 2.2 (rate limiting / backpressure)** + **Step 2.3 (fallback chain)** complete;
> a dev **test playground**. `mix precommit` green (97 tests).

---

## 1. Stack & layout

- **Phoenix 1.8** (JSON API + LiveView), **Bandit** HTTP server, **PostgreSQL** via **Ecto**.
- Binary-UUID primary keys, `utc_datetime` timestamps throughout.
- **Strict context boundary**: `lib/missiva/` (business logic) vs `lib/missiva_web/` (web). Controllers never touch `Repo` — all DB access goes through context modules.
- Every context function returns `{:ok, result} | Missiva.Errors.t()`. `@spec` on every public function (Credo strict).
- HTTP via **Req**. Passwords via **argon2**. Secrets-at-rest via **Cloak**.

### Supervision tree (`Missiva.Application`, `one_for_one`)
`Telemetry → Repo → Vault → [TelemetryUI] → DNSCluster → PubSub → Registry → DynamicSupervisor → RateLimiter → Oban → Endpoint`.
(`Registry` + `DynamicSupervisor` reserved for per-session processes; `RateLimiter` is the Hammer ETS token-bucket process; `Oban` runs the `dispatch` queue + Pruner; `TelemetryUI` is conditional and slated for removal in favour of LiveDashboard.)

### Two foundational decisions (override the original spec)
1. **Platform owns the providers** — tenants never supply credentials. Tenants configure allowed channels, rate limits, API keys, webhooks; provider credentials are platform/superadmin-level.
2. **Blind relay** — no message content and no full recipient are ever stored, only metadata + a masked recipient.

---

## 2. Domain model

Four contexts. All schemas use binary-id PKs and `utc_datetime` timestamps.

### 2.1 `Missiva.Accounts` — identity & access

| Schema | Table | Key fields |
|---|---|---|
| `Tenant` | `tenants` | `name`, `status` (`active\|suspended`) |
| `Operator` | `operators` | `email` (citext), `hashed_password` (argon2), `status`; **one per tenant** (unique) |
| `Admin` | `admins` | `email`, `hashed_password` — the superadmin, seeded out of band |
| `ApiKey` | `api_keys` | `name`, `key_hash` (SHA-256), `key_prefix`, `status` (`active\|revoked`), `last_used_at`, `revoked_at`; virtual `token` (`mva_…`, shown once) |

Functions: `register_tenant/2` (tenant + operator in a `Multi`), `authenticate_operator/2`, `authenticate_admin/2`, `get_operator/1`, `get_admin/1`, `create_admin/1`, `list_api_keys/1`, `create_api_key/2`, `get_api_key/2`, `revoke_api_key/1`, **`verify_api_key/1`** (active key whose tenant is active, tenant preloaded), **`touch_api_key/1`** (updates `last_used_at`).

### 2.2 `Missiva.Channels` — channel config & provider credentials

| Schema | Table | Key fields |
|---|---|---|
| `ChannelConfig` | `channel_configs` | `channel`, `enabled`, `rate_limit_per_minute` + `rate_limit_burst` (both nullable; nil rate = unlimited, nil burst defaults to the rate), `settings` (map); **inbound token**: `inbound_token_hash` (SHA-256) + `inbound_token_prefix`, virtual `inbound_token` (`whin_…`); unique `(tenant_id, channel)` |
| `ProviderCredential` | `provider_credentials` | `channel`, `name`, `credentials` (**encrypted** map), `status` (`active\|disabled`); partial-unique "one active per channel" |

Functions: `channel_types/0`, `list_channel_configs/1`, `get_channel_config/2`, `fetch_channel_config/2`, `create_channel_config/2`, `update_channel_config/2`, `delete_channel_config/1`, **`dispatch_limit/2`** (`tenant_id, channel` → `{:limited, per_minute, burst} | :unlimited`, used by the dispatch worker), **`fetch_channel_config_by_inbound_token/1`** (by hash, requires enabled config + active tenant, preloads tenant), **`rotate_inbound_token/1`**, `list_provider_credentials/0`, `get_provider_credential/1`, **`fetch_active_provider/1`**, `create_provider_credential/1`, `update_provider_credential/2`, `disable_provider_credential/1`.

### 2.3 `Missiva.Messaging` — messages & delivery lifecycle

| Schema | Table | Key fields |
|---|---|---|
| `Message` | `messages` | `channel`, `status` (default `queued`), `masked_recipient`, `provider_message_id`, `idempotency_key`, `failure_reason`, `fallback_of_id` (self-FK, set on a new-message fallback); virtual+redacted `recipient`; belongs_to tenant + api_key + fallback_of; has_one fallback_to; has_many delivery_events |
| `DeliveryEvent` | `delivery_events` | `status`, `channel` (which channel the event pertained to), `provider_raw_status`, `occurred_at`; belongs_to message |

- **Blind relay enforced at the changeset boundary**: `recipient` is virtual; `create_changeset`/`fallback_changeset` mask it (`RecipientMask`) into `masked_recipient` and the raw value is never persisted.
- **Unified lifecycle**: `queued → sent → delivered → read → failed`. (Across a fallback chain, a per-channel `:failed` event is recorded while the message is re-queued on the next channel; the message is terminal `:failed` only when the chain/cap is exhausted — see §5b.5.)
- `create_message/3` — **idempotent** on `(tenant_id, idempotency_key)`: returns the existing message on replay; otherwise builds + validates the **fallback chain** (over-cap → `:unprocessable_entity`), inserts the message **and** an initial `queued` `DeliveryEvent` **and** enqueues a `DispatchWorker` job (chain in the encrypted payload) in one `Multi` (with a unique-constraint race fallback).
- `get_message/2` — tenant-scoped; **preloads `delivery_events` oldest→newest** + `fallback_to`; invalid UUID → `:not_found`.
- `get_message_by_provider_id/1` — global lookup (used by DLR).
- `fetch_message/1` — global lookup by id (used by the dispatch worker).
- `record_event/2` — the **single status-transition entry point**: appends a `DeliveryEvent` and advances `Message.status` in one `Multi`.
- `advance_to_fallback/4` / `fork_to_fallback/4` — the fallback transitions (§5b.5).
- `list_messages/2` — tenant-scoped, newest-first, limit (default 50).

### 2.4 `Missiva.Webhooks` — tenant callback targets

| Schema | Table | Key fields |
|---|---|---|
| `Webhook` | `webhooks` | `type` (`:inbound`), `url` (validated http(s)), `secret` (**encrypted**, `whsec_…`, rotatable), `enabled`; unique `(tenant_id, type)` |

Functions: `list_webhooks/1`, `get_webhook/2`, `fetch_webhook/2`, `create_webhook/2`, `update_webhook/2`, `rotate_secret/1`, `delete_webhook/1`, **`deliver/3`** (see §5).

### 2.5 Cross-cutting infrastructure
- **Encryption at rest (Cloak)**: `Missiva.Vault` (in the supervision tree), `Missiva.Encrypted.Map` (provider creds), `Missiva.Encrypted.Binary` (webhook secret). Keys hardcoded in dev/test config; prod reads `CLOAK_KEY` in `runtime.exs`.
- **Single-source-of-truth enums** (leaf modules, avoid compile cycles): `Missiva.Channels.Type` = `whatsapp|sms|email|telegram`; `Missiva.Messaging.Status` = `queued|sent|delivered|read|failed`.
- **`Missiva.Messaging.RecipientMask`** — channel-aware masking (email vs phone).
- **Seeds** — idempotent superadmin (`priv/repo/seeds.exs`, env-overridable).
- **Factories** — ExMachina for every schema (`test/support/factory.ex`); virtual `token`/`secret`/`inbound_token` exposed for tests.

---

## 3. Errors → HTTP

`Missiva.Errors` defines typed tuples `{:error, reason}` / `{:error, reason, details}` over reasons `bad_request | unauthorized | forbidden | not_found | conflict | unprocessable_entity | internal_server_error`, plus `handle_changeset_error/1` (traverses changeset errors into a details map → `:unprocessable_entity`).

`MissivaWeb.FallbackController` maps each reason to its status code and renders. Controllers use `action_fallback` and return error tuples directly. JSON responses are wrapped `%{data: …}`; errors render `%{errors: %{detail: …}}`.

---

## 4. HTTP API (Step 1)

### Router pipelines & scopes
- `:api` → `accepts ["json"]`. `:browser` (session, CSRF, layouts). `:authenticated` → `MissivaWeb.Plugs.Auth`.
- `/health` forwarded to `MissivaWeb.Health.Router`.
- Public `/api`, authenticated `/api`, admin `/admin` (browser + LiveView `on_mount` auth hook), dev `/dev` (only when `:dev_routes`).

### 4.1 Authentication — `MissivaWeb.Plugs.Auth`
Bearer **API key** on every authenticated request:
- Reads `Authorization: Bearer <token>` → `Accounts.verify_api_key/1`.
- Success → `Accounts.touch_api_key/1` (**every request** — chosen contract), then assigns `:current_tenant` and `:current_api_key`.
- Missing/malformed header, unknown/revoked key, or suspended tenant → **401** `%{errors: %{detail: "Unauthorized"}}`, halted.
- The earlier JWT/Joken scaffold (`Auth.Token`, `Auth.TokenMock`, `token_verifier` config, `joken`/`jose` deps) was **removed**. The LiveView `AuthHook` (session-based admin auth) is separate and untouched.

### 4.2 `POST /api/messages` — send (authenticated)
- Request: flat JSON `{ "channel", "recipient", "content"? }` + optional **`fallback: [{channel, recipient, content?, new_message?}]`** chain; optional **`Idempotency-Key` header**.
- Controller builds an atom-keyed attrs map and calls `Messaging.create_message/3` with the assigned tenant + api key.
- **202 Accepted**; dispatch is async (§5b) and falls over through the chain (§5b.5). **Transparent replay**: a repeated `Idempotency-Key` returns the original message with the same 202 (no 409).
- Response (`MessageJSON.show/1`, wrapped `%{data: …}`): `id, channel, status, masked_recipient, provider_message_id, idempotency_key, fallback_of_id, inserted_at, updated_at`. The raw `recipient`/`content` are **never** returned or persisted.
- Errors: missing recipient / unknown channel / invalid or over-cap fallback chain → **422**; unauthenticated → **401**.
- `content` rides the encrypted dispatch payload to the provider; it is never persisted (blind relay).

### 4.3 `GET /api/messages/:id` — status (authenticated)
- `Messaging.get_message/2` (tenant-scoped). Unknown/cross-tenant id or malformed UUID → **404** (no cross-tenant leakage).
- Response (`MessageJSON.status/1`): the message fields **plus** an `events` array (`status` + `occurred_at` only — `provider_raw_status` stays internal), oldest→newest. Events appear on GET only; POST stays lean.

### 4.4 `POST /api/webhooks/:token` — inbound ingestion (public)
Provider → us. No API key (providers don't carry ours); the **token authenticates + routes**.
- `:token` → `Channels.fetch_channel_config_by_inbound_token/1` → `(tenant, channel)`. Unknown token → **404**.
- Resolves an **adapter** for the channel, calls `adapter.verify/2` (verify failure → **401**), then `adapter.parse/1`:
  - `{:dlr, %{provider_message_id, status, raw_status}}` → `Messaging.get_message_by_provider_id/1` (asserting the message's tenant matches the resolved config) → `record_event/2`.
  - `{:inbound, normalized}` → `Webhooks.fetch_webhook(tenant, :inbound)` → `Webhooks.deliver/3` (signed forward). Absent/disabled webhook → no-op.
  - `:ignore` → no-op.
- Always returns **204** on a resolved/verified token (providers just need an ack).

---

## 5. Webhooks: adapter seam + signing

### 5.1 Channel-agnostic adapter seam — `Missiva.Channels.Adapter`
Behaviour with `verify(conn, channel_config) :: :ok | {:error, :unauthorized}` and `parse(conn) :: {:dlr, …} | {:inbound, map} | :ignore`, plus `resolve/1` (channel → adapter via `:channel_adapters` config, default `Adapters.Generic`).

`Missiva.Channels.Adapters.Generic` (default): `verify` returns `:ok` (the unguessable token is the MVP auth); `parse` understands a simple envelope — `{"event":"dlr", "provider_message_id", "status"}` and `{"event":"inbound", …}` — mapping `status` strings to the unified enum without `String.to_atom`.

### 5.2 Outbound signing — `Missiva.Webhooks.Signature` + `Webhooks.deliver/3`
- Header **`missiva-signature: t=<unix>,v1=<hex>`** where `v1 = HMAC-SHA256(secret, "<t>.<body>")`. The timestamp lets tenants enforce a replay window.
- `deliver/3` (disabled webhook = no-op) JSON-encodes the payload, signs, and **POSTs via Req** — best-effort (`retry: false`), failures logged, not retried. Tenant-endpoint downtime is explicitly out of MVP scope. The Req call is configurable via `:webhook_req_options` (test uses `Req.Test`).

### 5.3 Raw-body cache — `MissivaWeb.CacheBodyReader`
Wired into the endpoint's `Plug.Parsers` `body_reader`. Keeps the exact request bytes (`raw_body/1`) so receivers can verify HMACs over the precise payload. Reused by the dev sink today; required by per-provider signature verification in Step 2.

---

## 5b. Async dispatch (Step 2.1)

Outbound send is **asynchronous** via **Oban** (free, Postgres-backed). Oban runs in the
supervision tree with `queues: [dispatch: 10]` + `Oban.Plugins.Pruner`; tests use `testing: :manual`.

### 5b.1 Outbound sender seam — `Missiva.Channels.Sender`
Behaviour `send(Outbound.t()) :: {:ok, %{provider_message_id}} | {:error, :transient, term} | {:error, :permanent, term}`, plus `resolve/1` (channel → sender via `:channel_senders` config, default `Senders.Loopback`). Distinct from the inbound `Channels.Adapter` (which is conn-based). `Missiva.Channels.Sender.Outbound` is a transient struct (`message_id`, `channel`, `recipient`, `content`, `credentials`) — **never persisted**.

`Missiva.Channels.Senders.Loopback` (default): mints a `loop_…` provider id and reports success; `content["simulate"] = "transient" | "permanent"` steers the failure branches so dev/tests exercise every path without a real provider.

### 5b.2 Enqueue — blind-relay preserved
`Messaging.create_message/3` adds the dispatch job to its existing `Multi` via `Oban.insert` — **exactly-once**, committed iff the message row commits; the idempotent replay and unique-race paths return before enqueueing, so a replay never enqueues a second job. The raw recipient + content are JSON-encoded, **Cloak-encrypted** (`Vault.encrypt!`), and base64'd into the job's `payload` arg — `oban_jobs` rows hold **no plaintext** recipient/content, and the `Message` schema is untouched. `MessageController.create` passes `content` through (still never cast into the schema).

### 5b.3 Worker — `Missiva.Messaging.DispatchWorker`
`queue: :dispatch, max_attempts: 5`. Per job: reload message (already-terminal → no-op; missing → `{:cancel, :message_not_found}`); **rate-limit gate** (§5b.4); `Channels.fetch_active_provider/1` (none → `record_event(:failed)` + `{:cancel, :no_active_provider}`); decrypt payload; `Sender.resolve(channel).send/1`. Result mapping: `{:ok, pmid}` → `record_event(:sent, pmid)`; `{:error, :transient, r}` → retry with backoff, or `record_event(:failed)` on the last attempt; `{:error, :permanent, r}` → `record_event(:failed)` + `{:cancel, r}`. Emits `[:missiva, :dispatch, :sent|:failed|:throttled]` telemetry (stub for OPEN-9 / LiveDashboard).

### 5b.4 Rate limiting / backpressure (Step 2.2) — `Missiva.Messaging.RateLimiter`
Per-(tenant, channel) throughput limit, **Hammer token bucket** over ETS (supervised, before Oban). The worker calls `Channels.dispatch_limit/2`: `:unlimited` → proceed; `{:limited, per_minute, burst}` → `RateLimiter.take({tenant_id, channel}, per_minute, burst)`. Over-limit → emit `:throttled` + `{:snooze, secs}` so Oban reschedules the job (Oban bumps `max_attempts`, so a snooze never burns a retry) — **backpressure, never drop**. Hammer's token bucket refills integer tokens at second granularity; per-minute semantics use a **60× token-unit scaling** (1 message = 60 units → refill `per_minute` units/s, capacity `burst*60`, cost `60`), keeping all inputs integers. The check runs *before* the provider call, and denied hits don't consume tokens. **Deferred (same limiter)**: per-provider ceiling (2.4), superadmin cap (Step 3), per-tenant daily quota (later).

### 5b.5 Fallback chain (Step 2.3)
A send carries an ordered chain: flat primary `{channel, recipient, content}` + optional `fallback: [{channel, recipient, content, new_message?}]`. `create_message/3` builds the chain, validates it (each fallback step needs a known channel + recipient; a `new_message` step needs content; total length ≤ `:fallback_max_depth`, default 3, else `:unprocessable_entity`), and enqueues a job whose **encrypted payload** is `%{chain, cursor}` — recipients/content never hit the `Message`/DB in the clear.

The worker attempts `chain[cursor]`. A **terminal-for-this-channel** outcome — `{:error, :permanent, _}`, `{:error, :not_permitted, _}`, or transient retries exhausted — triggers fallback if a next step exists and `cursor+1 < cap`:
- **same id** (default): `Messaging.advance_to_fallback/4` records a `:failed` `DeliveryEvent` for the old channel and updates the **same** `Message` to `{status: :queued, channel: next, masked_recipient: mask(next)}`, then re-enqueues at `cursor+1`.
- **new message** (`new_message: true` step): `Messaging.fork_to_fallback/4` marks the original `:failed` and inserts a **linked** `Message` (`fallback_of_id` = original) carrying the alternate content, then enqueues its first attempt.
Each step is its own Oban job, so retries/backoff/rate-limit-snooze apply per attempt. A duplicate/stale job (message already moved past this step) is a no-op (`message.channel != chain[cursor].channel`). When no step remains / the cap is hit → terminal `record_event(:failed)`. Telemetry adds `[:missiva, :dispatch, :fell_back]`. `GET` exposes per-event `channel`, plus `fallback_of_id` and `fallback_to_id` so a client can follow a forked chain.

## 6. Dev test playground (dev-only)

`MissivaWeb.DevPlaygroundLive` at **`/dev/playground`** (gated behind `:dev_routes`; absent in test/prod). Drives the **real HTTP API** (via Req to the running endpoint), so the auth plug, controllers, and fallback are exercised as a real client would.

Flows: **provision** a throwaway tenant + operator + API key + SMS channel config + inbound webhook pointed at a built-in sink; **send** a message; **check status + history**; **simulate dispatch** (assigns a `provider_message_id` via `record_event`, since real dispatch is Step 2); **simulate DLR**; **simulate inbound** → the app signs and forwards to `MissivaWeb.DevSinkController` (`/dev/sink/:token`, on the `:api` pipeline — **not** browser, to avoid CSRF), which broadcasts over PubSub back to the LiveView, which displays the payload with **live signature verification**.

The playground itself has no automated tests (its routes are compiled out in `:test`); its behaviour is covered indirectly by the API/context suites and was verified manually against a live server. **Standing convention: every new feature must be added to the playground.**

---

## 7. Resolved decisions & deferrals

### Resolved (Step 1)
- **OPEN-1 (idempotency)** — `Idempotency-Key` **header**; **transparent replay** (original resource, 202, no 409). Scope kept **per-tenant**; TTL kept **forever** (unchanged, revisit later).
- **OPEN-3 (inbound → tenant/channel)** — dedicated **hashed, rotatable inbound token** per `ChannelConfig`; embedded in the callback URL.
- **OPEN-5 (outbound signing)** — timestamped HMAC-SHA256 `missiva-signature`.

### Resolved (Step 2.1–2.3)
- **Async dispatch** + retry/backoff via **Oban**, with the outbound `Sender` seam and a loopback sender (§5b). Raw recipient/content travel Cloak-encrypted in the job payload (blind-relay at rest).
- **OPEN-2 (rate limiting)** — Hammer token bucket, per-(tenant, channel), `{:snooze}` backpressure (§5b.4); `rate_limit` reshaped to `rate_limit_per_minute` + `rate_limit_burst`.
- **FR-SEND-6 (fallback chain)** — ordered chain in the encrypted payload, same-id + new-message (`fallback_of_id`) models, config depth cap, per-event channel history (§5b.5).

### Deferred to Step 2.4 / OPEN-8 (provider-specific — need a concrete provider)
- Per-provider **signature verification** (FR-IN-4; `verify/2` is `:ok` for now) and per-provider **payload parsing / status mapping** (concrete adapters replace `Generic`).
- Concrete channel senders/adapters + per-provider rate **ceiling** (2.4); superadmin rate-limit/fallback **cap** UI (Step 3); per-tenant daily quota (later).
- Forwarding **retry/queue**; tenant-endpoint downtime (explicitly out of MVP).
- Dashboard + superadmin (Step 3); drop `TelemetryUI` for LiveDashboard.

Full open-items index: `docs/DESIDERATA.md` §6 and `TODO.md`.

---

## 8. Migrations applied
`tenants, citext, operators, admins, api_keys, provider_credentials, channel_configs, messages, delivery_events, webhooks, add_inbound_token_to_channel_configs, add_oban_jobs, reshape_channel_config_rate_limit, add_channel_to_delivery_events, add_fallback_of_to_messages`.

## 9. Commands
`make up` (Postgres) · `mix setup` · `mix phx.server` · `mix test` · **`mix precommit`** (compile warnings-as-errors → deps.unlock --unused → format → test) — run before committing.
