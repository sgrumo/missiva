# TODO

Placeholders and deferred decisions to revisit. See `docs/DESIDERATA.md` §6 (OPEN items)
for the full list.

## Idempotency (OPEN-1)

- `Messaging.create_message/3` currently dedups on `(tenant_id, idempotency_key)` and returns
  the **existing message** on a replay. Still undecided: key **TTL** (keys are remembered
  forever right now), key **scope** (per-tenant vs per-API-key), and the exact
  duplicate-response contract at the API layer (original id + 200 vs 409). Revisit when wiring
  the send endpoint.

## Rate limiting (OPEN-2)

- `ChannelConfig.rate_limit` is currently a **placeholder**: a single nullable integer with a
  `> 0` validation. The real shape is undecided — window vs. token bucket, per-second vs.
  per-minute, burst vs. sustained, per-tenant quota vs. per-provider ceiling. Revisit when we
  design rate limiting/backpressure and update the schema accordingly.
