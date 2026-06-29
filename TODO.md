# TODO

Placeholders and deferred decisions to revisit. See `docs/DESIDERATA.md` §6 (OPEN items)
for the full list.

## Idempotency (OPEN-1)

- `Messaging.create_message/3` currently dedups on `(tenant_id, idempotency_key)` and returns
  the **existing message** on a replay. Still undecided: key **TTL** (keys are remembered
  forever right now), key **scope** (per-tenant vs per-API-key), and the exact
  duplicate-response contract at the API layer (original id + 200 vs 409). Revisit when wiring
  the send endpoint.

## Rate limiting (OPEN-2) — ✅ RESOLVED (Step 2.2)

- **Token bucket** (Hammer/ETS), **per-(tenant, channel)**, **per-minute** rate with a separate
  **burst**. Schema reshaped: `rate_limit` → `rate_limit_per_minute` + `rate_limit_burst` (nil
  rate = unlimited, nil burst = rate). Backpressure via Oban `{:snooze}` (no drop). See
  `docs/TECHNICAL.md` §5b.4.
- **Still deferred**: per-**provider** ceiling (Step 2.4, with real provider limits + a
  `ProviderCredential` field), superadmin rate-limit **cap** (Step 3, with the superadmin UI),
  per-tenant **daily quota** (later). All reuse `Missiva.Messaging.RateLimiter`.
