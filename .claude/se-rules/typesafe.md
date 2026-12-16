# TypeSafe / System One (Jev) in product code

> For features **this repo ships**. The harness's own use of Jev is a separate thing —
> that lives in `~/.claude/se-harness/bin/jev.mjs` and never touches your dependencies.

TypeSafe's System One models (flagship: **Jev**) return typed judgments with calibrated
probabilities instead of generated text. One POST carries a `state` and a map of typed
questions; the answers come back under the same keys. It is not a type checker, despite
the name.

## When it is the right tool

Reach for it where ordinary code needs *semantic* understanding and the output feeds a
decision your code then makes:

- **Routing** — pick a handler and its typed arguments from a natural-language request.
- **Extraction by selection** — find candidate values in code, let a judgment pick the
  intended one, then copy or normalize it in code. Never let the model invent the value.
- **Ranking / reranking** — score retrieved candidates against a query.
- **Verification** — check a specific claim against its evidence; escalate the uncertain.
- **Grading** — score content along dimensions you define, then weight them in code.

## When it is the wrong tool

Stop at the first line that applies:

1. A rule, lookup table, regex, or SQL query already answers it → use that. Deterministic
   beats calibrated, always, and costs nothing.
2. The output is prose a human reads → that is a text model's job, not Jev's.
3. The answer must be exactly right every time (money, auth, tenancy, permissions) → a
   probability is not a permission. Code decides; a judgment may only inform it.
4. You need reasoning, chain-of-thought, or an explanation → wrong model class.

## How to build with it

- **SDK, not hand-rolled HTTP.** `npm install @typesafe-ai/sdk` (Node 20+). House rule is
  JS/TS, so the JavaScript SDK — it carries retries, backoff and `retry-after` handling
  that a hand-written `fetch` will not.
- **Key stays server-side.** `TYPESAFE_API_KEY` is read from the environment by the SDK.
  It never reaches a browser bundle, a React component, or a client-side route handler.
  A web app calls its own backend, which calls TypeSafe. This is the same boundary as
  any other provider credential — see `.claude/se-rules/aws.md`.
- **Validate the answer at the boundary.** A typed response guarantees the *shape*, not
  the truth. The answer crosses into your system like any other external input: it gets
  a response DTO and validation, per `dto.md`. A `choice` whose option set drifted from
  your enum is a runtime bug waiting to happen.
- **Thresholds live in code, not in the model.** Confidence and probability are inputs to
  a policy your code owns. Write the threshold as a named constant with the reason beside
  it, and tune it against your own data — a cookbook's number is an example, not a law.
- **Ask independent questions together.** One call ingests the state once and evaluates
  every question against it in parallel. Speculative questions are fine; state each
  premise explicitly and let code consume only the branch that applies. A second call is
  warranted only when an answer is needed to *fetch* the next evidence.
- **Multi-tenant state.** Whatever goes into `state` leaves your process. Send one
  tenant's data per call, filtered by the current tenant id exactly as `tenant.md`
  requires, and strip PII that the judgment does not need.
- **Budget.** 64k tokens for state plus all questions; 32k for state plus the longest
  single question. Input is charged, output is free.

## Failure handling

The call is a network dependency on a third party. It gets the same treatment as any
other provider in `debug.md`: a timeout, a bounded retry on `429`/`529`, and a defined
behaviour when it is unavailable. Decide explicitly whether the feature **degrades**
(fall back to a deterministic default) or **fails** (surface an error) — never let an
unavailable judgment silently become a `false`.

Record its failure signatures and correlation keys as a row in `debug.md`, so a
production incident involving it is debuggable like anything else.

## Review expectations

A reviewer should flag, as MAJOR:

- A hand-rolled "ask an LLM and parse the JSON out of its reply" step doing routing,
  classification, extraction or scoring — that is what this primitive replaces, and the
  parse step is the bug.
- An API key reachable from client-side code.
- A raw answer used as a decision with no threshold and no defined low-confidence path.
- A judgment standing in for an authorization, tenancy, or money check.
