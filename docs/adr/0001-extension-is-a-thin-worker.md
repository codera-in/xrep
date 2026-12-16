---
version: 0.2.0
owner: se-architect
status: accepted in part (owner approved 2026-12-10). Stages 1 and 2 built; stages 3 to 5 not started
---

# ADR 0001 — The Chrome extension is a thin worker; the Mac app is the brain

## Context

The extension is about 4,900 lines of TypeScript in `extension/src`. Most of it is business logic:

- `background/orchestrator.ts` (1,902 lines): scheduling, tracks, caps, follower logic.
- `background/claudeClient.ts` (393), `studio.ts` (325), `jevClient.ts` (139): Claude and Jev calls, Studio agents, hook generation.
- `background/scheduler.ts` (120), `storage.ts` (407): alarms and all settings.

The Mac app (XRep Studio) already owns caps, cooldowns, strikes, the job queue and the Keychain. It has its own Studio view and Settings view. Two places hold settings, and the extension is the heavier one. The platform-warning lesson also says the extension should not decide limits.

## Decision

The extension is a **thin worker** with three jobs only:

1. **Read and act on the page.** Content scripts scrape posts, find composers, type a draft, and show the reply mark and overlay. Nothing else touches a page.
2. **Relay.** Each action is a message to the Mac app over the local bridge (`127.0.0.1:4789`). The extension does not call Claude or hold keys.
3. **Show status.** A small side panel shows connection, cooldown and today's counts, read from the Mac app.

The Mac app is the **brain**. It owns:

- All settings (every tab moved from the extension's Settings page).
- The Anthropic and Jev keys (macOS Keychain).
- Every Claude and Jev call: reply drafts, hooks, Studio agents, product posts.
- Scheduling, tracks, caps, cooldowns, strikes, the approval queue and logs.

## Split

| Moves to the Mac app | Stays in the extension |
|---|---|
| All Settings tabs; keys; model | Content scripts: scrape, find composer, type draft |
| `orchestrator.ts` scheduling and tracks | Reply mark and overlay (`content/replyDrafter.ts`) |
| `claudeClient.ts`, `studio.ts`, `jevClient.ts` | Message relay (`background/index.ts`, thin) |
| `scheduler.ts`, queue, logs | Side panel status |
| Follower logic (off; see analytics gate) | Passive watcher: none (removed) |

Pure logic in `shared/replyDrafter.ts` moves to the Mac app or is duplicated as a tiny check. The Mac app's `/accounts/reply-budget` already answers the decision.

## Consequences

- Each action becomes a bridge call. The bridge must stay on `127.0.0.1` and stay small.
- If the Mac app is not running, the extension does nothing and says so. This is the fail-closed behaviour the reply drafter already has.
- Extension tests shrink to DOM and relay tests. Mac tests cover settings, Claude calls and scheduling.
- The extension's storage holds only its own UI preferences (for example, auto-draft on or off).

## Migration (staged, each stage shippable on its own)

1. Settings UI: move all six tabs to the Mac app (mock: `extension/design/mocks/mac-runner-settings.html`, awaiting approval). The extension keeps a one-line link.
2. Keys and Claude: the Mac app holds the Anthropic and Jev keys in Keychain and makes every Claude call. The reply drafter asks the Mac app for a draft.
3. Studio and hooks: `studio.ts` and `GENERATE_HOOKS` move to the Mac app.
4. Scheduling: `orchestrator.ts` tracks and `scheduler.ts` move. The extension runs no alarms.
5. Remove dead extension code and its tests.

## Open questions

- Q1: Does the reply drafter's Claude call go through the Mac app (recommended, stage 2)?
- Q2: Do the model IDs move to Claude 5.5 as part of stage 2?

## Versions

- 0.1.0 (2026-12-10): proposed; owner direction "extension should be lightweight worker". No code moved yet.
