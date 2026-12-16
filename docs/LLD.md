---
version: 0.1.0
owner: se-senior-engineer
---

# Low-Level Design — <feature or module>

> One LLD per implemented feature (copy to `docs/lld/<feature>.md` when there are
> several). Written at `/se-plan` Plan stage; the file-by-file map the implementer
> follows and the reviewer checks. Every edit bumps `version:` + adds a
> `docs/VERSION-HISTORY.md` row.

## File-by-file plan

<!-- path → what changes and why; reference HLD sections and contract IDs. -->

| File | Change | Contract/HLD ref |
|---|---|---|
| <!-- src/routes/x.ts --> | <!-- add POST handler: validate DTO → service → 201 --> | <!-- EP-3 --> |

## Interfaces & types

<!-- New/changed DTOs, service signatures, repository methods. -->

## Error handling

<!-- Which failures map to 422/404/409; envelope shape; retries/idempotency. -->

## Test plan hooks

<!-- The cases docs/TEST-PLAN.md gains from this feature, incl. tenant-isolation
     and pitfall-regression cases. -->
