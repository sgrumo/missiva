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
- Pick a job/queue mechanism (Oban likely) for non-blocking dispatch + retry with backoff
  (FR-RL-3). Note: dispatch needs the **raw recipient transiently** — it must travel in the
  job args, not be persisted on `Message`.
- Define the **`Adapter` behaviour** (canonical message → provider call); core dispatch stays
  channel-agnostic (FR-CH-3).
- **Rate limiting / backpressure** — resolve **OPEN-2** (algorithm + the `ChannelConfig.rate_limit`
  shape, currently a placeholder int).
- **Fallback chain** (FR-SEND-6) per DESIDERATA §5.2 (same-id-if-permitted vs new message;
  per-channel recipient; superadmin-capped retries).
- Per-channel deep design (**OPEN-8**), starting with **WhatsApp** (service window, templates
  **OPEN-4**, credential/token lifecycle **OPEN-6**).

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
  channel_configs, messages, delivery_events, webhooks, add_inbound_token_to_channel_configs.
