# Desiderata — Messaging Abstraction Platform

> Status: **draft / pre-implementation.** This document captures the intended shape of
> the platform and the decisions made so far. It is the reference we agree on *before*
> writing code. Items marked **OPEN** are deliberately deferred and will be designed later.

## 1. What we are building

A multi-tenant platform that sits between client applications and a set of heterogeneous
messaging providers. Clients talk to **one stable REST API** and never deal with
provider-specific quirks; the platform absorbs the differences between channels
(initiation rules, templating, identity formats, rich-content support, delivery feedback).

Two surfaces in the MVP:

1. **Messaging REST API** — send a message, check its status, receive inbound messages and
   delivery receipts.
2. **Configuration dashboard** — a web UI where a tenant operator sets up the channels they
   may use, rate limits, webhooks, and API keys.

MVP channels: **WhatsApp, SMS, Email, Telegram.**
Nice-to-have later: Apple Messages, Signal, RCS, Discord.

## 2. Decisions that define the architecture

These two decisions **override the original requirements draft** and are the foundation of
everything else.

### 2.1 The platform owns the providers — tenants never bring credentials

The tenant does **not** supply or manage provider accounts. The platform owns and operates
the underlying provider accounts (Meta Cloud API, the SMS provider, the email provider, the
Telegram bot, etc.), including their verification, billing, and ToS liability.

Consequences:
- Provider credentials are **platform/superadmin-level configuration**, encrypted at rest.
  They are *not* a tenant dashboard feature.
- The tenant dashboard configures only: which channels the tenant is allowed to use, rate
  limits (within superadmin caps), API keys, and webhook URLs. **A tenant never sees a token.**
- One channel ⇒ one provider, handled by the platform. The tenant does not choose a provider.

### 2.2 We are a blind relay — no message content, no recipient stored

The platform stores **no message content and no full recipient addresses.** We persist only
the metadata required to give the tenant a stable identifier and a delivery lifecycle.

Consequences:
- A `Message` stores: `id`, `tenant_id`, `channel`, `status`, timestamps,
  `provider_message_id`, `idempotency_key`, and a **masked recipient** (e.g. `+39••••••12`,
  `j•••@mail.com`) for dashboard display only.
- The `Contact` entity from the original draft **disappears.** Recipients are passed per
  request, used transiently for dispatch, and never persisted in full.
- Strong privacy / GDPR posture: we cannot leak what we never store. Data-retention questions
  largely evaporate.

## 3. Actors & tenancy

| Actor | How they authenticate | What they do |
|---|---|---|
| **Superadmin** | dashboard login | Watches every self-registered tenant; manages platform provider credentials; sets caps (max retries, rate-limit ceilings); enables/disables channels per tenant. |
| **Tenant operator** | dashboard login (username/password + session) | **One operator per tenant.** Self-signup. Configures the tenant's allowed channels, rate limits, API keys, webhooks; views recent message metadata. |
| **Client application** | API key (bearer token) | Calls the messaging API to send messages and query status. |
| **End-user / recipient** | — | Receives messages; may reply (inbound). |

- **One operator per tenant** in the MVP (model should not make multi-user impossible later).
- **Self-signup** for tenants; superadmin observes all registrations.
- All tenant data, configuration, and usage are **isolated per tenant** (FR-AUTH-3).

## 4. Domain model (MVP)

| Entity | Key attributes | Notes |
|---|---|---|
| **Tenant** | `id`, `name`, `status` | Top-level isolation boundary. Created via self-signup. |
| **Operator** | `id`, `tenant_id`, `email`, `password_hash`, `status` | One per tenant in MVP. |
| **ApiKey** | `id`, `tenant_id`, `hash`, `status`, `last_used_at` | **Hashed at rest** (never stored in clear). Create/revoke from dashboard. |
| **ChannelConfig** | `id`, `tenant_id`, `channel`, `enabled`, `rate_limit`, capability/limit overrides | One per channel the tenant is allowed to use. **No credentials here** — see §2.1. |
| **ProviderCredential** | `id`, `channel`, `credentials` (encrypted), `status` | **Platform-level**, managed by superadmin. Shared sender pool in MVP. |
| **Message** | `id`, `tenant_id`, `channel`, `status`, `masked_recipient`, `provider_message_id`, `idempotency_key`, timestamps | **No content, no full recipient.** Canonical lifecycle id returned to the client. |
| **DeliveryEvent** | `id`, `message_id`, `status`, `timestamp`, `provider_raw_status` | Normalized status transition; timestamped history. |
| **Webhook** | `id`, `tenant_id`, `type` (inbound \| status), `url`, `secret` | Tenant callback targets. |

> **Sender identity:** MVP uses a **shared platform pool** (recipients see a generic platform
> sender). The model must leave room to attach a **per-tenant sender identity** later (own
> number / own `From` domain) without a schema rewrite. Treated as future work.

## 5. Functional desiderata

### 5.1 Send (FR-SEND)
- Authenticated REST endpoint accepts an outbound message: recipient, channel (or fallback
  chain), content (text + optional media/structured elements).
- Validate recipient, channel, and content against the channel's **capability descriptor**
  before accepting.
- **Persist message metadata and return a unique message id synchronously**; actual dispatch
  is **asynchronous / non-blocking**.
- **Idempotency key** prevents duplicate sends on retry. *(Scope & TTL — see OPEN-1.)*
- **Recipient format is channel-dependent**: today a phone number or an email; extensible to
  Telegram `chat_id`, Discord webhook URL, etc.
- **Rich content degrades gracefully** when a channel doesn't support it.

### 5.2 Fallback chain (FR-SEND-6) — refined
- Triggered by **both** a hard send failure **and** a "not permitted" condition (e.g. outside
  the WhatsApp service window).
- The tenant configures the **number of retries / the ordered channel chain**, **capped by
  the superadmin**.
- **Message-id behaviour depends on the channel:**
  - if the next channel permits it, **reuse the same message id**;
  - if the channel requires a different message model, a **new message** is used — the tenant
    must supply that alternate content.
- **The recipient can change per channel** (e.g. phone number for SMS, email for Email),
  supplied as part of the fallback configuration/request.

### 5.3 Status (FR-STAT)
- Endpoint to query current status of a message by id.
- Every provider status maps onto a **unified lifecycle**:
  `queued → sent → delivered → read → failed`.
- **Timestamped history** of transitions per message (`DeliveryEvent`).
- ~~Push status updates to a tenant webhook (FR-STAT-4)~~ — **deferred for now** (ignore in MVP).

### 5.4 Inbound (FR-IN)
- Receive inbound messages from providers via webhook endpoints.
- Normalize inbound payloads into the canonical model.
- Forward normalized inbound messages to the tenant's configured webhook.
- **Verify webhook authenticity** (signature/token) **per provider**.
- *Resolving which tenant + channel an inbound provider callback belongs to* — see OPEN-3.

### 5.5 Channels (FR-CH)
- Common **adapter interface**; core dispatch logic is channel-agnostic.
- MVP adapters: **WhatsApp, SMS, Email, Telegram.**
- New channels can be added **without changing core dispatch**.
- **Capability descriptor per channel**: media support, buttons, max length, initiation rules.
- **WhatsApp service window** (free-form vs. template) is handled. Templates are **synced
  periodically from Meta**; full design deferred (OPEN-4). Each channel will get its own
  detailed architecture pass.

### 5.6 Dashboard (FR-DASH)
- Add / edit / remove the tenant's **channel configurations** (no credentials — see §2.1).
- Configure **rate limits** per channel (within superadmin caps).
- Create / revoke **API keys**.
- Configure **inbound and status webhook URLs**.
- **Recent messages view**: shows **metadata + masked recipient** (id, channel, status,
  timestamps, provider message id). No content, no full recipient.
- Basic **usage counters** per channel *(Could)*.
- **Superadmin views**: see §5.9.

### 5.7 Rate limiting & resilience (FR-RL)
- Configurable rate limits **per provider/channel**, plus **per-tenant quotas**.
- **Backpressure, not drop**, when limits are reached.
- **Retry transient provider failures with exponential backoff.**
- Concrete algorithm (token bucket vs. window), backpressure queue bounds, and expiry — OPEN-2.

### 5.8 Auth & security (FR-AUTH)
- API: **API key (bearer)** on every request; keys **hashed** at rest.
- Dashboard: **username/password + session** for operators and superadmin.
- **Per-tenant isolation** of all data and configuration.
- **Provider credentials encrypted at rest** (platform-level store).
- **Media uploads**: accepted up to a size limit (**symbolic 4 MB for now**), stored in
  **MinIO** (S3-compatible) object storage.

### 5.9 Superadmin (platform owner)

The superadmin is the **platform operator (me)** — a single, platform-level role that sits
above all tenants. It is not a tenant and is not created via self-signup; it is provisioned
out of band.

Responsibilities:
- **Tenant oversight**: see every self-registered tenant; view their status; suspend /
  reactivate / remove a tenant; observe registrations as they happen.
- **Platform provider credentials**: add, rotate, and disable the platform-owned provider
  credentials (Meta, SMS, Email, Telegram) — encrypted at rest. Tenants never see these.
- **Caps & policy**: set the ceilings that bound tenant self-service — max retries / fallback
  depth, rate-limit ceilings, per-channel enablement per tenant.
- **Platform analytics & operational health** via **Phoenix LiveDashboard**: live process /
  memory / request metrics, Ecto query stats, and custom telemetry (messages sent per
  channel, send/delivery/failure rates, queue depth, provider error rates). Mounted under the
  authenticated admin scope and **restricted to the superadmin only**.

Notes:
- LiveDashboard is the **operational/observability** surface (system health + telemetry),
  distinct from the tenant's own per-channel **usage counters** (FR-DASH-7), which are
  tenant-scoped product analytics.
- The superadmin role is **provisioned out of band** (seeded via config/migration/CLI), not
  through self-signup.
- **LiveDashboard is the only observability UI** — `TelemetryUI` is dropped (to be removed
  from the supervision tree during implementation). Custom business metrics (per-channel
  sends, lifecycle transitions) are emitted as `:telemetry` events and surfaced through
  LiveDashboard's metrics page. LiveDashboard is live/in-memory and resets on restart; no
  historical persistence in the MVP. Exact metric set — OPEN-9.
- Access control: LiveDashboard and all superadmin views live behind an admin-only
  authorization check, separate from the tenant operator session.

## 6. Open items (deliberately deferred)

| ID | Topic | Note |
|---|---|---|
| **OPEN-1** | Idempotency key scope & TTL | Per-tenant vs per-key; how long remembered; response on duplicate (original id + 200, or 409). User is still thinking about it. |
| **OPEN-2** | Rate-limit algorithm & backpressure shape | msgs/sec vs /min, burst vs sustained, queue depth/TTL before a message expires. Later. |
| **OPEN-3** | Inbound → tenant/channel resolution | How a shared provider webhook resolves to the right tenant+channel without collisions (likely per-config webhook path/token). Later. |
| **OPEN-4** | WhatsApp templates | Periodic sync from Meta; storage, variable binding, send-time reference. Needs a dedicated design pass. |
| **OPEN-5** | Webhook signing scheme (outbound to tenant) | How tenants verify a callback is genuinely from us. To be designed. Tenant-endpoint downtime explicitly **not** handled in MVP. |
| **OPEN-6** | Credential lifecycle (token refresh) | Designed when we implement the WhatsApp channel. |
| **OPEN-7** | Per-tenant sender identity | MVP is a shared pool; per-tenant identities (own number / `From` domain) come later. |
| **OPEN-8** | Per-channel deep architecture | Each of WhatsApp/SMS/Email/Telegram gets its own detailed design pass. |
| **OPEN-9** | Superadmin metric set | Exact custom telemetry surfaced in LiveDashboard (per-channel sends, lifecycle transition rates, queue depth, provider error rates) and any retention/aggregation. |

## 7. Non-goals for the MVP

- No SLA / formal uptime guarantees.
- No message content or full-recipient persistence (blind relay).
- No tenant-managed provider credentials.
- No multi-user-per-tenant roles (one operator per tenant).
- No handling of tenant-webhook downtime/buffering.
- Single deployment region.

## 8. Tech context (from `CLAUDE.md`)

Phoenix 1.8 (JSON API + LiveView) on PostgreSQL/Ecto, Bandit HTTP server, binary-UUID PKs,
esbuild/Tailwind. Strict context separation (`lib/<app>/` vs `lib/<app>_web/`); controllers
go through context modules, typed error tuples + `FallbackController`, swappable auth via
config. Async dispatch and per-session processes fit the existing `Registry` +
`DynamicSupervisor` supervision tree; background job/queue mechanism for async send + retry
to be chosen during implementation.
