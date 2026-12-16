---
version: 0.1.0
owner: se-architect
---

# High-Level Design — <feature or module>

> One HLD per major feature/module (copy this file to `docs/hld/<feature>.md` when
> the project has several). Written at `/se-plan` Design stage, before code. Every
> edit bumps `version:` + adds a `docs/VERSION-HISTORY.md` row.

## Problem & scope

<!-- What this feature does and explicitly does NOT do. Link the PRD criteria. -->

## Contract surface

<!-- The API-CONTRACT.md rows this feature adds/changes: endpoints, DTOs, status
     codes, tenant-scoped flags. -->

## Data model changes

<!-- New/changed entities, tenant column + leading composite index, migrations. -->

## Flows

<!-- The 2–3 sequences that matter: happy path, key failure path, any async. -->

## Risks & pitfalls check

<!-- Which docs/PITFALLS.md entries touch this territory, and how the design
     avoids each. Required — /se-review's PM checks this. -->
