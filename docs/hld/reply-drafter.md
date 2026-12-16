---
version: 0.3.0
owner: se-architect
---

# High-Level Design — Reply drafter (X and LinkedIn)

## Problem & scope

When the owner opens a reply box (X) or comment box (LinkedIn), XRep shows a small mark. Its overlay drafts a reply and types it into the box. With auto-draft on, it types on open. The owner always clicks Reply or Comment.

In scope:
- Detect a reply or comment box opening on x.com and linkedin.com (read-only watch).
- Show the XRep mark and overlay (approved in `extension/design/mocks/reply-drafter.html`).
- LinkedIn: ask Personal or Company Page before drafting. X: single profile, no chooser.
- Draft from the post. If the box has text, use that text as context and keep its point, tone and addressee.
- Type the draft into the box. Never click Reply or Comment.
- Before typing, check the Mac app's cooldown and daily reply cap.

Out of scope:
- Posting, sending, liking, following, or any other automated click.
- Drafting for posts or DMs outside a reply or comment box.
- Changing the Mac app's caps or cooldown rules.
- Any scheduled or background run. Drafting happens only on an opened box.

Acceptance criteria: `review/reply-drafter/requirements.md` (AC1–AC7).

## Contract surface

Bridge (`127.0.0.1:4789`, served by `mac/Sources/XRepMacCore/LocalBridgeServer.swift`). The bridge is the only API boundary.

| Method | Path | Status | Change |
|---|---|---|---|
| GET | `/health` | 200 | Existing. Already returns `paused` and `pauseMessage`. The extension reads these for the cooldown check. No change. |
| GET | `/accounts/reply-budget` | 200 / 503 | **New.** Returns, per account: `id`, `platform`, `kind` (`personal` \| `company_page`), `label`, `repliesSentToday`, `dailyReplyCap`, `pausedUntil` (nullable). Read-only. |
| POST | `/drafts/typed` | 200 / 404 / 409 | **New.** Extension reports one typed draft: `accountId`, `platform`, `postUrl`, `charCount`, `typedAt`. Returns `{ok, remaining}`. 409 with `reason: "cap"` when over the cap, or `reason: "paused"` during a cooldown. 404 for an unknown account. Increments `repliesSentToday` only on success. |

Tenant: no multi-tenant surface. The bridge is local, single-user, and serves one Mac.

Auth: the bridge stays on `127.0.0.1` with no key, as it does today. The new routes follow the same rule.

Claude calls go through the Mac app: `POST /claude/messages` on the same bridge. The Mac app adds the Anthropic key from the Keychain, allows only the listed models and a token cap, and counts tokens. The extension holds no key and needs no new host permission. With the Mac app off, drafts are unavailable.

## Data model changes

None in the Mac app's storage beyond the counters that already exist (`repliesSentToday`, `dailyReplyCap` on `SocialAccountProfile`). The new `/drafts/typed` route increments `repliesSentToday`.

Extension storage: one new key `replyDrafter` (`{ autoDraftOnOpen: boolean, selectedProfileByPost: Record<postUrl, accountId> }`). `selectedProfileByPost` is capped at the last 200 entries so storage stays small.

## Flows

**1. Open a box, auto-draft on (X):**
1. Content script on `x.com` watches for a reply dialog (`[role="dialog"] [data-testid="tweetTextarea_0"]`, existing selectors in `interactor.ts`) via `MutationObserver`. Watching only reads the DOM.
2. The XRep mark is inserted next to the box. The overlay opens with Draft and the switch.
3. Read the post text and the box text (read-only).
4. `GET /health`. If paused, stop and show `pauseMessage` in the overlay.
5. `GET /accounts/reply-budget`. If `repliesSentToday >= dailyReplyCap`, stop and show it.
6. Background service worker calls Claude with the post, plus the box text as context if present.
7. Content script types the draft into the box, one chunk at a time, using the existing `typeHumanLike` pacing.
8. `POST /drafts/typed`. The owner reviews and clicks Reply.

**2. LinkedIn comment box:** same as 1, but step 2 shows the profile chooser first. Draft is disabled until a profile is chosen. The choice is stored in `selectedProfileByPost`.

**3. Failure path:** if the box is not found, Claude fails, or the bridge is down, nothing is typed. The overlay shows the reason. Failures are not retried automatically.

Async: steps 4–6 are async. The mark shows a spinner until the draft is ready. No timers run after the box closes.

## Risks & pitfalls check

`docs/PITFALLS.md` has no Active entries. Risks from this design:

1. **Safe Copilot rule is lifted for this feature.** `extension/src/content/index.ts` and `extension/src/background/index.ts` block DOM writes and say so in messages. The owner approved the change in `review/reply-drafter/requirements.md`. Only the reply and comment box write is allowed. Follow, like, post, and send remain blocked, with tests in `extension/tests/dom.test.ts` still asserting that.
2. **Account-level abuse risk.** Typing on many replies quickly can trigger platform checks. Mitigations: the Mac app's cooldown and cap, `typeHumanLike` pacing, and no automatic clicks. The cap is the owner's real safety limit. Open question Q4 below.
3. **Draft leaks.** Sending post text to Anthropic is already done by `generateReply`. No new data leaves the machine.
4. **Selector drift.** X and LinkedIn change their DOM often. Selectors go in one module (`extension/src/content/composer.ts`, new) with a test per selector, and failures are logged to Debug & Logs.
5. **Cap counting.** The extension can't see whether the owner clicked Send. The design counts a typed draft as one reply. This is conservative: it may undercount the owner's remaining budget, never overcount.

## Decisions taken at build (owner said "build it")

- Q4: a typed draft counts toward `dailyReplyCap`. The extension cannot see sends, so this is the conservative choice.
- Q5: auto-draft is on by default, as in the approved mock, and can be switched off in the overlay.
- Daily counters now reset on each calendar day. Before this change, `repliesSentToday` and `postsSentToday` were never reset, so a daily cap would have blocked for good after one day. `counterDay` on each account records which day the counts belong to.
- Bridge URL comes from `productPosts.bridgeUrl`, the same setting the rest of the extension uses, defaulting to `127.0.0.1:4789`.

## Versions

- 0.2.0 (2026-12-10): decisions Q4 and Q5 taken; `/drafts/typed` status codes set to 200/404/409; daily counter reset added to the Mac app.
- 0.1.0 (2026-12-10): first draft, for owner agreement.
