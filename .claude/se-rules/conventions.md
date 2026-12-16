# Repo conventions

> Catch-all for anything repo-specific the other files don't cover. Edit freely.

## Stack

- Two parts in one repo (see `README.md`):
  - `extension/` — Chrome Manifest V3 extension. TypeScript + Vite + Vitest, jsdom for DOM tests.
    Build: `npm run build`. Tests: `npm test`. Typecheck: `npm run typecheck`.
  - `mac/` — XRep Studio, a native macOS app in Swift. Package: `Package.swift`
    (`XRepMac` UI target, `XRepMacCore` logic target). Tests: `swift test`.
- Local bridge: `extension/bridge/server.mjs`, bound to `127.0.0.1:4789`, served by the Mac app
  (`LocalBridgeServer.swift`). It is the only API boundary.
- **Scripting (house rule, all repos): every script is JavaScript or TypeScript** —
  build scripts, tooling, hooks, migrations, one-offs. Python only when a project
  specifically requires it, and that requirement is written down here.

## Ownership split (the most important rule here)

- The extension **runs jobs and reports platform warnings**. It must not decide limits.
- The Mac app **owns caps, cooldowns, strike counts and pause state**. Business limits live
  in `mac/Sources/XRepMacCore/SafetyPolicy.swift`, not in the extension.

## Folder layout (extension)

- `extension/src/background/` — service worker and job runner.
- `extension/src/content/` — content scripts that run on x.com and LinkedIn.
- `extension/src/popup/`, `extension/src/options/`, `extension/src/shared/` — UI and shared types.
- Tests live beside the code under `extension/tests/`.

## Naming

- Files: kebab-case. Types/classes: PascalCase. Variables/functions: camelCase.
- Swift files follow the existing PascalCase file-per-type layout.

## Errors

- Extension: a failed platform action is reported as a typed warning message, never swallowed.
- Mac app: domain errors are typed Swift enums; the bridge maps them to HTTP status codes.

## Testing

- Every change to `SafetyPolicy` (caps, cooldowns, strikes) has a Swift test proving the limit holds.
- Every bridge endpoint has a test proving invalid input is rejected.
- Coverage target: see `rules.json` (`frontendLogicTarget`). No tenant tests apply (single user, local).

## Git

- Conventional commits. PRs reviewed against these rules.

## Scope notes (assumed at /se-init)

> Assumed: repo type `frontend`, personas architect/frontend/qa/reviewer/pm/ux — the repo has
> no hosted API, no database and no infra, so `dba`, `developer`, `devops`, `tenant.md`,
> `aws.md` were not installed. Mode `lite` for a solo project. Revisit if a hosted backend appears.
