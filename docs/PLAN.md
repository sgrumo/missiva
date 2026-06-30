# Build Plan & Handoff

> Living handoff doc. Read this first after a context reset, alongside `docs/DESIDERATA.md`
> (requirements) and `TODO.md` (deferred placeholders). Today's baseline: the full MVP
> **data model** is built, tested, and green under `mix precommit` (46 tests).

## Where we are

App renamed to **Missiva** (`:missiva`, modules `Missiva` / `MissivaWeb`). Postgres via
`make up`. Nothing committed yet — all work is in the working tree.

### Done — domain model across four contexts (all with migrations, schemas, context modules, factories, tests)

| Context | Schemas | Notes |
|---|---|---|
| `Missiva.Accounts` | `Tenant`, `Operator`, `Admin`, `ApiKey` | One operator per tenant (unique). Admin = superadmin, seeded out of band. API keys: SHA-256 hash + prefix, plaintext shown once. argon2 passwords. |
| `Missiva.Channels` | `ChannelConfig`, `ProviderCredential` | ChannelConfig tenant-scoped, no creds. ProviderCredential platform-level, **encrypted** creds, partial-unique "one active per channel". |
| `Missiva.Messaging` | `Message`, `DeliveryEvent` | **Blind relay**: no content, no full recipient. Raw recipient is a virtual field → masked at the changeset boundary, never persisted. Unified status lifecycle. Idempotent `create_message/3`. `record_event/2` is the single transition entry point. |
| `Missiva.Webhooks` | `Webhook` | Tenant inbound callback. `type` enum is `[:inbound]` for now. Auto-generated, **encrypted**, rotatable `secret`. |

### Supporting infrastructure done
- **Cloak encryption at rest**: `Missiva.Vault` (in supervision tree), `Missiva.Encrypted.Map`
  (provider creds), `Missiva.Encrypted.Binary` (webhook secret). Keys: dev/test hardcoded in
  config; prod reads `CLOAK_KEY` in `runtime.exs`.
- **Single-source-of-truth enums** (leaf modules to avoid compile cycles):
  `Missiva.Channels.Type` (`whatsapp|sms|email|telegram`),
  `Missiva.Messaging.Status` (`queued|sent|delivered|read|failed`).
- **`Missiva.Messaging.RecipientMask`** — channel-aware masking.
- Seeded superadmin (`priv/repo/seeds.exs`, env-overridable, idempotent).
- ExMachina factories for every schema; `valid_password/0` helper.

## Two foundational decisions (override the original spec — keep in mind always)
1. **Platform owns the providers.** Tenants never supply credentials; creds are
   platform/superadmin-level. Tenant dashboard only sets allowed channels, rate limits, API
   keys, webhooks.
2. **Blind relay.** No message content, no full recipient stored — only metadata + masked
   recipient.

## Foundational working agreements
- **Review every Ecto schema/migration before writing it** (show fields/types/indexes/changeset, get OK).
- **No explanatory/convention comments** in code.
- Conventions live in `CLAUDE.md` (contexts return `{:ok, _} | Errors.t()`, `@spec` everywhere,
  binary-id + utc_datetime, generators, etc.).
- Per-model migrations are generated with `mix ecto.gen.migration` (never hand-created). When
  two migrations land in the same second, bump the later one's timestamp so FK order holds.

## Next steps (not started) — suggested order

### 1. Web layer — REST messaging API ✅ COMPLETE
The API surface from DESIDERATA §3.1. Wire the deferred decisions here.
- ~~**API-key auth plug**~~ ✅ DONE. `MissivaWeb.Plugs.Auth` does bearer API-key auth via
  `Accounts.verify_api_key/1`, calls `touch_api_key/1` on every request (no throttle — chosen),
  assigns `:current_tenant` + `:current_api_key`, 401s otherwise. JWT scaffold removed
  (`Missiva.Auth.Token`/`TokenMock`, `token_verifier` config, `joken`/`jose` deps).
  `ConnCase.authenticate/2` now takes an api_key (factory exposes virtual `token`).
  Tests: `test/missiva_web/plugs/auth_test.exs`.
- ~~**POST send**~~ ✅ DONE. `POST /api/messages` → `MessageController.create` →
  `Messaging.create_message/3`. **202 Accepted**; flat request body (`channel`, `recipient`);
  `Idempotency-Key` **header**; **transparent replay** (returns the original message, no 409 —
  so `create_message/3` was left unchanged). Response wrapped `%{data: ...}` via `MessageJSON`,
  masked recipient only, raw recipient never returned. Errors via `FallbackController` (422 on
  missing recipient / unknown channel, 401 unauthenticated).
  Tests: `test/missiva_web/controllers/message_controller_test.exs`.
  **OPEN-1 remainder still deferred**: key **scope** kept per-tenant, **TTL** kept "forever".
  Content body field accepted but not persisted/dispatched (blind relay; dispatch is Step 2).
- ~~**GET status**~~ ✅ DONE. `GET /api/messages/:id` → `MessageController.show` →
  `Messaging.get_message/2` (now preloads `delivery_events` oldest→newest; guards invalid UUID →
  404; tenant-scoped, 404 on miss/cross-tenant). `MessageJSON.status/1` adds an `events` array
  (`status` + `occurred_at` only — `provider_raw_status` stays internal). Events on GET only;
  POST stays lean. Tests in `message_controller_test.exs`.
  Status webhook push (FR-STAT-4) deferred per DESIDERATA §5.3.
- ~~**Inbound + DLR webhooks (provider → us)**~~ ✅ DONE (channel-agnostic plumbing).
  `POST /api/webhooks/:token` (public scope). **OPEN-3 resolved**: per-`ChannelConfig`
  **inbound token** (hashed `inbound_token_hash` + prefix, virtual `inbound_token`, rotatable
  via `Channels.rotate_inbound_token/1`; `fetch_channel_config_by_inbound_token/1` requires
  enabled config + active tenant). **Adapter seam** `Missiva.Channels.Adapter` (`verify/2`,
  `parse/1`, `resolve/1` via `:channel_adapters` config) with `Adapters.Generic` default. DLR →
  `get_message_by_provider_id/1` (tenant-checked) → `record_event/2`. Inbound → `Webhooks.deliver/3`.
- ~~**Outbound webhook signing (us → tenant)**~~ ✅ DONE. **OPEN-5 resolved**: `Missiva.Webhooks.Signature`
  → header `missiva-signature: t=<unix>,v1=<hmac_sha256(t.body)>` keyed by `Webhook.secret`.
  `Webhooks.deliver/3` signs + POSTs via `Req` (best-effort, `retry: false`, disabled webhook = no-op;
  test stub via `:webhook_req_options` + `Req.Test`).
- JSON responses wrapped `%{data: ...}`; errors via `FallbackController`.

**⚠️ Deferred to Step 2 / OPEN-8** (provider-specific, can't be concrete without a real provider):
  per-provider signature **verification** (FR-IN-4, `verify/2` currently `:ok` — token is the MVP
  auth) and per-provider payload **parsing**/status-mapping (concrete adapters replace `Generic`).
  Also deferred: retry/queue for forwarding; tenant-endpoint downtime (explicitly out of MVP, §6).

### 2. Async dispatch + channel adapters

#### 2.1 Dispatch spine ✅ COMPLETE
- ~~**Job/queue mechanism**~~ ✅ **Oban** (free, Postgres-backed). Child in the supervision
  tree; `queues: [dispatch: 10]` + `Oban.Plugins.Pruner`; `testing: :manual` in test. Migration
  `add_oban_jobs` (`Oban.Migration.up/down`).
- ~~**Outbound adapter seam**~~ ✅ `Missiva.Channels.Sender` behaviour (`send/1`) + `resolve/1`
  (config `:channel_senders`, default `Senders.Loopback`), separate from the inbound
  `Channels.Adapter`. Canonical `Missiva.Channels.Sender.Outbound` struct (message_id, channel,
  recipient, content, credentials) — built transiently, never persisted.
- ~~**Worker**~~ ✅ `Missiva.Messaging.DispatchWorker` (`max_attempts: 5`): reloads the message
  (terminal → no-op), `fetch_active_provider/1` (none → `:failed` + `{:cancel,…}`), calls the
  sender, maps `{:ok, pmid}` → `record_event(:sent)`, `{:error, :transient, _}` → retry/backoff
  (last attempt → `:failed`), `{:error, :permanent, _}` → `record_event(:failed)` + cancel.
  Emits `[:missiva, :dispatch, :sent|:failed]` telemetry.
- ~~**Enqueue**~~ ✅ inside the `create_message/3` `Multi` via `Oban.insert` (exactly-once, tied
  to the message insert; replay/race paths never enqueue). **Blind-relay preserved**: raw
  recipient + content are JSON-encoded, **Cloak-encrypted** (`Vault.encrypt!`), base64'd into the
  job's `payload` arg — `oban_jobs` rows never hold plaintext recipient/content; the `Message`
  schema is untouched. `MessageController.create` threads `content` through (still never cast).
- ~~**Loopback sender**~~ ✅ default `Senders.Loopback`: mints `loop_…` ids; `content["simulate"]`
  = `"transient"|"permanent"` drives the failure branches. Playground now does **real async
  dispatch** (provisions loopback provider creds; "refresh status" shows `:sent` + provider id).

#### 2.2 Rate limiting / backpressure ✅ COMPLETE
- ~~**OPEN-2 algorithm**~~ ✅ **Hammer token bucket** over ETS (`Missiva.Messaging.RateLimiter`,
  in the supervision tree before Oban). Per-(tenant, channel) key. Per-minute semantics with
  integer-only Hammer inputs via a 60×-token-unit scaling (refill `per_minute` units/s,
  capacity `burst*60`, cost `60`).
- ~~**`rate_limit` shape**~~ ✅ reshaped: `rate_limit` → **`rate_limit_per_minute`** + new
  **`rate_limit_burst`** (nil burst → defaults to the per-minute rate; nil rate → unlimited).
  Migration `reshape_channel_config_rate_limit`. `Channels.dispatch_limit/2` returns
  `{:limited, per_minute, burst} | :unlimited`.
- ~~**Backpressure**~~ ✅ `DispatchWorker` gates on `RateLimiter.take/3` before the provider call;
  over-limit → `{:snooze, secs}` (Oban reschedules without burning a retry) + `[:missiva,
  :dispatch, :throttled]` telemetry. Never drops. Playground has a rate-limit control.
- **Deferred (reuse the same `RateLimiter`)**: per-provider ceiling → 2.4 (needs a field on
  `ProviderCredential` + real provider limits); superadmin rate-limit cap → Step 3 (needs the
  superadmin surface); per-tenant daily quota → later.

#### 2.3 Fallback chain (FR-SEND-6) ✅ COMPLETE
- ~~**Ordered chain**~~ ✅ request shape: flat primary `{channel, recipient, content}` + optional
  `fallback: [{channel, recipient, content, new_message?}]` (backward compatible). The chain
  lives **Cloak-encrypted** in the job payload (`%{chain, cursor}`) — never on `Message`.
- ~~**Trigger**~~ ✅ a step that hard-fails (`:permanent`), is **`:not_permitted`** (new sender
  outcome, e.g. WhatsApp window), or exhausts transient retries → falls over to the next step.
  Single-attempt sends behave exactly as before (terminal `:failed`).
- ~~**Per-step recipient + message-id model (both)**~~ ✅ same-id by default (`advance_to_fallback`:
  one stable id, `channel`/`masked_recipient` mutate, `:failed` event for the old channel, re-queue);
  `new_message: true` step → `fork_to_fallback` spawns a **linked new message** (`fallback_of_id`
  self-FK) carrying the alternate content, original marked `:failed`. Worker re-enqueues per step
  (Oban-native retries/backoff/snooze per attempt).
- ~~**Superadmin cap**~~ ✅ config `:fallback_max_depth` (default 3 total attempts); chain over the
  cap → **422** at send. Superadmin-UI wiring deferred to Step 3 (same as the rate-limit cap).
- ~~**History**~~ ✅ `DeliveryEvent.channel` records which channel each event pertained to;
  `GET` exposes per-event `channel` + `fallback_of_id`/`fallback_to_id`. Playground has a
  simulate-outcome + fallback control.

#### 2.4 Per-channel deep design (OPEN-8) — IN PROGRESS

##### Telegram ✅ COMPLETE
- **Outbound** `Missiva.Channels.Senders.Telegram`: `POST .../bot<token>/sendMessage` via `Req`
  (`%{chat_id: recipient, text: content["text"], parse_mode?: content["parse_mode"]}`). Bot token
  from `ProviderCredential.credentials["bot_token"]`. Result mapping: `403` (bot blocked / can't
  initiate) → **`:not_permitted`** (triggers fallback); `429`/`5xx`/transport error → `:transient`;
  every other Bot API error → `:permanent`. No DLRs (Telegram bot sends have none).
- **Inbound** `Missiva.Channels.Adapters.Telegram`: `verify/2` constant-time-compares the
  `X-Telegram-Bot-Api-Secret-Token` header (set as the `setWebhook` secret = the channel's inbound
  token) against `inbound_token_hash`; `parse/1` normalizes `message` updates → `{:inbound, …}`,
  ignores every other update kind.
- **Wiring**: real sender + adapter registered only in the `runtime.exs` **prod** block — dev/test
  keep Loopback + Generic so the playground stays a pure simulator. Sender HTTP is test-stubbable via
  `:telegram_req_options` (mirrors `:webhook_req_options`). Both modules unit-tested directly
  (`test/missiva/channels/senders/telegram_test.exs`, `.../adapters/telegram_test.exs`).

##### Next — WhatsApp / SMS / Email
- **WhatsApp** (service window, templates **OPEN-4**, credential/token lifecycle **OPEN-6**) +
  per-provider **rate ceiling**; SMS / Email mirror the same sender + adapter pattern.

### 3. Dashboard (LiveView) + superadmin
- Operator auth (session, `Accounts.authenticate_operator/2`), self-signup
  (`Accounts.register_tenant/2`).
- Tenant CRUD over channel configs, API keys, webhooks; recent messages view
  (metadata + masked recipient).
- **Superadmin** (DESIDERATA §5.9): tenant oversight, platform provider credentials, caps;
  **Phoenix LiveDashboard** as the only observability UI — **drop `TelemetryUI`** (remove the
  conditional child in `application.ex`, the dep, config, and the CLAUDE.md tree note).

## Open items index (full detail in DESIDERATA §6 / TODO.md)
OPEN-1 idempotency · OPEN-2 rate limiting · OPEN-3 inbound→tenant resolution ·
OPEN-4 WhatsApp templates · OPEN-5 outbound webhook signing · OPEN-6 credential lifecycle ·
OPEN-7 per-tenant sender identity · OPEN-8 per-channel architecture · OPEN-9 superadmin metrics.

## Quick commands
- `make up` — Postgres · `mix ecto.migrate` · `mix test` · `mix precommit` (run before committing)
- Migrations applied: tenants, citext, operators, admins, api_keys, provider_credentials,
  channel_configs, messages, delivery_events, webhooks, add_inbound_token_to_channel_configs,
  add_oban_jobs, reshape_channel_config_rate_limit, add_channel_to_delivery_events,
  add_fallback_of_to_messages.
