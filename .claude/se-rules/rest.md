# REST conventions

> Edit this file to match your repo. Skills read it as the source of truth for how
> HTTP APIs are shaped here. Keep `rules.json` in sync for the static hooks.

## Resources are nouns, plural

- Collections: `/orders`, `/users`, `/invoices`
- Items: `/orders/{orderId}`
- Sub-resources: `/orders/{orderId}/line-items`
- **Never** put verbs in URLs. `POST /orders`, not `POST /createOrder`.

## Methods map to operations

| Operation | Method | URL | Success status |
|---|---|---|---|
| List | `GET` | `/orders` | `200` |
| Read one | `GET` | `/orders/{id}` | `200` |
| Create | `POST` | `/orders` | `201` + `Location` header |
| Replace | `PUT` | `/orders/{id}` | `200` (idempotent) |
| Partial update | `PATCH` | `/orders/{id}` | `200` |
| Delete | `DELETE` | `/orders/{id}` | `204` (idempotent) |

- `GET` and `HEAD` are **safe** — no side effects, ever. A `GET` handler that
  creates/updates/deletes is a bug.
- `PUT` and `DELETE` are **idempotent** — calling twice == calling once.

## Status codes (the contract)

- `400` malformed request (not valid JSON, etc.)
- `401` unauthenticated
- `403` authenticated but not allowed (incl. cross-tenant access attempts)
- `404` resource not found **within the current tenant**
- `409` conflict (e.g. unique constraint, version mismatch)
- `422` request well-formed but failed DTO validation
- `5xx` only for genuine server faults; never for client mistakes

## Error body shape

All errors return a consistent JSON envelope:

```json
{ "error": { "code": "VALIDATION_FAILED", "message": "human readable", "details": [] } }
```

## Pagination, filtering, sorting

- Pagination via `?limit=&cursor=` (cursor-based preferred) or `?page=&pageSize=`.
- Filtering via query params (`?status=open`), never via request body on `GET`.
- Sorting via `?sort=createdAt&order=desc`.
