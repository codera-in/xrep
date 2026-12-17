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

## Retired

## Completed
