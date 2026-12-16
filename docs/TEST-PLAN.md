---
version: 0.1.0
owner: se-qa
---

# Test Plan — <project>

> The QA-owned coverage map. `/se-review`'s QA agent signs off against this; the
> pitfall-regression section is REQUIRED and grows with every pitfall (each
> docs/PITFALLS.md entry's `Test:` path lands here). Every edit bumps `version:` +
> adds a `docs/VERSION-HISTORY.md` row.

## Strategy

<!-- Test runner, layers (unit/integration/e2e), how the suite runs in CI,
     coverage expectations per layer. -->

## Standing suites

| Suite | What it proves | Path |
|---|---|---|
| Tenant isolation | tenant A can never read/mutate tenant B (expect 404) | <!-- test/tenant/ --> |
| DTO validation | invalid input on every mutating route → 422 + envelope | <!-- test/validation/ --> |
| Error paths | 404 / 409 / idempotent PUT & DELETE asserted | <!-- test/errors/ --> |

## Pitfall regressions (grows with docs/PITFALLS.md)

| Pitfall | Test | Added |
|---|---|---|
| <!-- P-001 --> | <!-- test/regressions/p001-*.test.ts --> | <!-- YYYY-MM-DD --> |

## Per-feature coverage

<!-- One row per shipped feature: LLD ref → the cases that guard it. -->
