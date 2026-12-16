# Version History

> One row per version bump of any versioned document in this repo (`.claude/se-rules/*`,
> architecture docs, HLD/LLD, `API-CONTRACT.md`, agent/skill definitions). Append-only;
> newest row first. "Author" is whoever made the change (person, or skill + round).

| Date | File | Version | Author | Reason |
|---|---|---|---|---|
| 2026-12-10 | docs/adr/0001-extension-is-a-thin-worker.md | (new) 0.1.0 | se-architect / sedhu | ADR: extension is a thin worker, Mac app is the brain (proposed) |
| 2026-12-10 | docs/adr/0001-extension-is-a-thin-worker.md | 0.1.0 → 0.2.0 | se-architect / sedhu | Stage 1 (settings in Mac app) and stage 2 (keys in Keychain, Claude and Jev via bridge) built; Q1 decided yes |
| 2026-12-10 | docs/hld/reply-drafter.md | 0.2.0 → 0.3.0 | se-plan / sedhu | Drafter's Claude call goes through the Mac app proxy; extension holds no key |
| 2026-12-10 | docs/hld/reply-drafter.md | 0.1.0 → 0.2.0 | se-plan / sedhu | Build decisions Q4/Q5, bridge status codes, daily counter reset |
| 2026-12-10 | docs/hld/reply-drafter.md | (new) 0.1.0 | se-plan / sedhu | First HLD for the reply drafter, for owner agreement |
| 2026-12-10 | .claude/se-rules (init) | 0.10.0 | se-init / sedhu | Scaffolded for frontend repo; tenant, AWS, dba, devops not installed |
| <!-- YYYY-MM-DD --> | <!-- docs/HLD.md --> | <!-- 0.1.0 → 0.2.0 --> | <!-- sedhu / se-review round 2 --> | <!-- why the change was made --> |
