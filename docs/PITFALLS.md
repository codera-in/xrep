# Pitfalls

> Retro log for this repo. When a reviewer catches something the implementer missed,
> the implementer appends an **Active** entry here — including *why* it was missed, not
> just what it was. Skills read the Active section as extra rules before implementing.
>
> Lifecycle: **Active** → **Retired** (no longer applicable — code/feature removed,
> assumption changed) or **Completed** (addressed by a durable change — a `.claude/se-rules/`
> rule, a hook, a test, a template). Move the whole entry; never delete history.

## Active

<!-- template — copy for each new pitfall; IDs are sequential and never reused.
     An entry WITHOUT a regression test is incomplete — the test is what makes the
     lesson permanent. Caught-in can be: review round, dev, or production.
### P-001 — <short title>
- Date: YYYY-MM-DD · Feature: <feature-slug> · Caught in: <review round N | dev | production>
- Missed by: se-senior-engineer · Caught by: <se-qa (QA-3, MAJOR) | user | Sentry>
- What happened: <the defect / omission>
- Root cause (retro): <why it was missed, and WHICH PHASE let it through — planning, design, implementation, or review>
- Prevention: <the rule/check/habit that would have caught it; promoting this into .claude/se-rules/, a hook, or the test suite moves the entry to Completed>
- Test: <path/to/regression.test — fails before the fix, passes after; REQUIRED>
- Linear: <issue id — ticket updated with root cause + prevention>
-->

### P-001 — fal caricature request timed out silently
- Date: 2026-12-16 · Feature: comic-character · Caught in: dev (owner testing)
- Missed by: implementer · Caught by: user ("showing the spinner but after that I don't see any result")
- What happened: "Create my character" asked fal for 4 images in one request. Drawing took longer than URLSession's 60 s default, the call failed, and Settings had no place to show the error, so the spinner stopped and the button came back as if nothing had happened.
- Root cause (retro): implementation. The fal call was only tested against a fake transport, which answers instantly, and the new Settings section had no error state. No live call was made before telling the owner it worked.
- Prevention: generation calls set an explicit timeout (FalClient.requestTimeout = 180 s); multi-image requests run as parallel single-image requests; every async action in a settings section shows its failure inline.
- Test: mac/Tests/XRepMacTests/PostImageTests.swift ("Comic with me…": fal 500 shows characterError; 4 POSTs each with timeoutInterval >= 180)
- Linear: none

### P-002 — a fix applied to one reply path, not its copies
- Date: 2026-12-17 · Feature: x-reply-tracks · Caught in: production (owner's Recent Activity)
- Missed by: implementer · Caught by: user ("how are we missing this in the tests?")
- What happened: X leaves out the reply box in a covered window. Auto-replies got a fallback (reply from X's compose page); Handshake, Mentions and approving a queued reply each had their own copy of the POST_REPLY call without it, so they failed every run while the window was covered. Mentions also returned on failure with no log entry, and a queued reply was removed from the queue before posting and lost when posting failed.
- Root cause (retro): implementation and tests. The reply step was copied four times, so the fix landed in one copy. The test fake answered every unknown content-script message with { ok: true }, so the compose-page step was never exercised, and every test used a fake where the reply box always worked.
- Prevention: one shared reply step (postReplyWithFallback) for every reply path; a table test runs every reply path against "reply box not drawn", both with the fallback working and failing. A new reply path is added to that table.
- Test: extension/tests/orchestrator.test.ts ("<path>: reply box under the post not drawn (covered window)"; fails for all four paths with the fallback disabled)
- Linear: none

### P-003 — the model's notes posted as a public X reply
- Date: 2026-12-18 · Feature: claude-model-families · Caught in: production (live reply on X)
- Missed by: implementer · Caught by: user ("bot leaked it", "how did our test miss that?")
- What happened: an auto-reply went out reading "this is a networking post, so a warm intro with the user's products. output format: single sentence, under 140 chars, all lowercase. i'm building … let me check the…". The newer model, with thinking off, wrote its plan as the reply; the 140-token limit cut it mid-thought; the code cut anything over 260 chars with "..." and posted it.
- Root cause (retro): implementation and tests. Moving to model families (and unblocking the proxy's 400s the same day) changed which model answered, with no live check of real replies. The reply code trusted any text block: it ignored stop_reason, truncated instead of refusing, and had no check for notes-like text. Every test fed a tidy, finished fake answer, so the bad shapes a real model returns were never exercised.
- Prevention: one guard (finishedReplyText) on every auto-posted text: refuse on stop_reason max_tokens, on notes-like phrases (looksLikeLeakedReasoning), and over 260 chars — skip, never cut. Room to finish (max_tokens 400) and an output-only rule in each prompt. After changing a model, model settings or the proxy, read a few real replies in the log before leaving auto-post on.
- Test: extension/tests/claudeClient.test.ts ("Replies never post leaked notes or half a thought": the exact leaked text, a max_tokens stop, an over-long reply, and ordinary replies that must pass)
- Linear: none

## Retired

## Completed
