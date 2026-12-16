# Debug rules — this repo's provider map

> Edit per repo; keep current — `/se-debug` reads this to know WHERE to look and HOW.
> This file is **committed**: topology and interaction methods only. Credentials,
> endpoints, and tokens live in the gitignored `infra.env` (referenced by VAR name).

## Provider inventory

One row per system the app talks to. Fill only what exists; add rows as integrations
land (a provider missing from this table is invisible to debugging — add it the day
it's integrated).

| Provider | Role | Envs | How to interact | Access (infra.env var / MCP) |
|---|---|---|---|---|
| Postgres | primary DB | local/qa/prod | psql read-only; check slow queries, locks, row counts | `<ENV>_DATABASE_URL_RO` |
| API logs | request logs | local/qa/prod | per `<ENV>_LOG_SOURCE` (cloudwatch/ssh/local-cmd) | `<ENV>_LOG_GROUP` etc. |
| Sentry | errors/traces | qa/prod | Sentry MCP (grouped issues, stack traces) | MCP `sentry` |
| Redis | cache/queue | — | `redis-cli -u … INFO`, key inspection, queue depth | `<ENV>_REDIS_URL` |
| PostHog | product analytics | prod | MCP/API: event stream for the failing flow | `POSTHOG_*` |
| Payments (<name>) | billing | prod | provider dashboard/API: charge + webhook status | `PAYMENT_*` |
| SMS/OTP (<name>) | messaging | prod | delivery logs/API: message status per recipient | `SMS_*` |

## Per-provider notes

For each provider, capture the three things that make correlation fast:

### <provider>
- **Failure signatures**: what it looks like in OUR logs when this provider is the
  culprit (e.g. `ECONNREFUSED :6379` = Redis down; `429` from payment API = rate
  limit; OTP "delivered" but user says no SMS = carrier filtering).
- **Correlation keys**: how to join our logs to theirs (request-id header, event
  name, charge id, message sid, user/tenant id).
- **Read-only checks**: the 1–3 exact commands/queries to run first.

## Correlation playbook (the order /se-debug walks)

1. Our API logs first — get the failing request-id and timestamp.
2. Follow the request's path (ARCHITECTURE.md) and check each provider it touches,
   in order, using the correlation keys above.
3. External-provider incidents: check the provider's status page before blaming
   code; a provider outage is a `/se-devops` finding, not a bug fix.
4. Everything read-only; every finding cites which provider + which signature.
