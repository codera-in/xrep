# Versioning & pitfalls rules

> Edit this file to match your repo. Skills read it in Step 0; keep `rules.json.review`
> in sync (skills read the prose, hooks read the JSON).

## Versioned documents

These documents carry a version and may not be edited without bumping it:

- `.claude/se-rules/*.md` and `rules.json` (this repo's conventions)
- architecture docs, HLD / LLD documents (wherever they live — default `docs/`)
- `API-CONTRACT.md`
- agent / skill / rules definitions committed in this repo

Rules:

1. Every versioned document declares its version near the top — frontmatter
   `version: X.Y.Z` for markdown, a `"version"` field for JSON.
2. **Every edit bumps the version** (semver-ish: breaking convention change = minor,
   clarification/typo = patch) **and appends a row to the version-history file**
   (default `docs/VERSION-HISTORY.md`): date, file, old → new version, author
   (who — person, or skill + review round), and the reason for the change.
3. An edit without a bump + history row is incomplete. Reviewers treat it as a
   MAJOR finding.

## Pitfalls file

- Location: `docs/PITFALLS.md` (or `PITFALLS.md` at the repo root if there is no
  `docs/`). Committed — it is only useful if it persists.
- Every bug — caught in review, in dev, or in production — gets an **Active** entry:
  what happened, root cause (*why* it was missed and which phase let it through),
  prevention, **a regression test (required — the entry is incomplete without its
  `Test:` path)**, and a comment on the related Linear ticket explaining the
  prevention.
- Lifecycle: Active → **Retired** (no longer applicable) or **Completed** (the
  prevention became a durable rule/check/test). Move entries, never delete them.
- Implementing skills read the **Active** section before writing code and treat each
  entry as an additional rule.
