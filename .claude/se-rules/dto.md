# DTO validation

> All input crossing an API boundary is validated **before** it enters the system.
> A handler must not read `req.body` and use it without validating first.

## Default validator

- Library: **zod** (change here + in `rules.json` if your repo uses joi / class-validator).
- Each endpoint declares a **request DTO** and a **response DTO**.
- Validation runs at the boundary (route/controller), producing a typed, trusted object.
  Everything downstream treats that object as safe; everything from the client before
  validation is untrusted.

## Where validation happens

- Request body → validated against the request DTO. Failure → `422` with the consistent
  error envelope and field-level `details`.
- Query/path params → validated and coerced (strings → numbers, enums checked).
- The validated DTO is what flows into the service layer. Raw `req.body` does not.

## Response DTOs

- Responses are shaped by an explicit response DTO — never `res.json(dbRow)` directly.
  This prevents leaking internal columns (incl. other tenants' ids, soft-delete flags,
  password hashes).
- **Every API is properly typed.** Each success response (2xx other than 204) is
  described in the generated OpenAPI document by that response DTO — declared on the
  handler, never inferred from a generic, an inline object literal or an interface the
  generator cannot see. List endpoints declare their page wrapper
  (`{ data: T[], nextCursor }`) through one shared helper. The spec generator fails
  on a bare success response, and the review pre-flight reports `untyped-responses`.

## Shared schemas (frontend ⇄ backend)

- Prefer a shared validation schema (e.g. a `packages/contracts` workspace) so the React
  client validates form input against the **same** shape the server enforces. The client
  validation is UX; the server validation is the security boundary.

## What "validated" means

- Presence, type, format, range, and enum membership are all checked.
- Unknown/extra fields are stripped or rejected (no mass-assignment).
- `tenant_id` is **never** an accepted input field (see `tenant.md`).
