---
version: 0.1.0
owner: se-architect
---

# Architecture — <project>

> Seeded by `/se-init`; filled by `/se-architect` during the first `/se-plan` and
> kept honest thereafter: if the code and this document disagree, this document is
> the bug. Every edit bumps `version:` + adds a `docs/VERSION-HISTORY.md` row.

## System shape

<!-- One diagram-in-words or mermaid block: clients → API → services → data.
     What are the deployable units? What talks to what? -->

## Tenancy model

<!-- The security boundary. Tenant column, where the tenant id comes from
     (auth context only), global tables and their justification. Mirrors
     .claude/se-rules/tenant.md — this file says WHAT this system does, tenant.md says
     what every system must do. -->

## Data topology

<!-- Primary store, RLS on/off, caches, queues, file storage. -->

## Hosting topology

<!-- Per .claude/se-rules/aws.md: compute shape, DB, identity, CDN, IaC location. -->

## Key decisions

<!-- Dated ADR-lite list: decision, why, what was rejected. Newest first. -->
- <!-- YYYY-MM-DD — chose X over Y because … -->
