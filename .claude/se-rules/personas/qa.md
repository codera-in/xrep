# QA persona rules (read by se-qa)

> Edit per repo. The testing pyramid, defined per layer — each layer has its own
> job, cadence, and bar. docs/TEST-PLAN.md is the living map of all of it.

## Unit tests (many)

- Pure logic only — no network, no DB, no filesystem; milliseconds each.
- Every service-layer branch and every DTO schema edge (min/max/enum/optional).
- Naming: `<unit>.test.ts` beside the code or under `test/unit/`, mirroring paths.
- Run: on every commit locally and in CI; a red unit test blocks everything.

### Coverage bar (from rules.json.testing — house defaults)

- **Backend repos: TDD + 100% unit coverage. Non-negotiable.** Red test before
  implementation, always; coverage measured on the changed code in CI. There is
  **no agent-grantable exception**: any shortfall requires the USER's explicit,
  quoted approval, recorded in the review report and as a pitfall. Unreachable
  lines are a design smell to fix, not an exclusion to configure.
- **Coverage is execution, not evidence.** A unit test asserts its
  interactions and its result: every stubbed or spied collaborator carries
  `toHaveBeenCalledTimes(n)` and, per call, `toHaveBeenNthCalledWith(i, …exact
  args)` (a collaborator that must not run: `toHaveBeenCalledTimes(0)`); every
  method under test has its return value, resolved value or thrown error
  asserted exactly. A spy with no positional call assertion, or a call whose
  result is not asserted, is a MAJOR — a green coverage number does not clear it.
- **Frontend repos: pragmatic.** All logic (hooks, state, data transforms,
  validation) covered; presentational markup may be lighter. Set the number in
  this file per repo (default target 80% on logic paths).

## Integration tests (some)

- API-level against a real database (local container or test instance) — the layer
  where the house rules are *proven*, not assumed:
  - **Tenant isolation**: per resource, tenant A cannot read/mutate tenant B → 404.
  - **Validation**: invalid input on every mutating route → 422 + error envelope.
  - **Error paths**: 404 / 409 / idempotent PUT & DELETE asserted.
- Run: per PR in CI. Slower is fine; flaky is not — a flaky test gets fixed or
  quarantined with an issue, never retried into green.

## End-to-end tests (few)

- Only the critical money paths (signup/login, the core product flow, payment when
  it exists) — a handful, browser-level, against a deployed environment.
- Run: pre-release and nightly, NOT per-commit. E2E failures page a human.
- Startup-scale rule: if an e2e case can be an integration case, it is.

## Regression suite (grows forever)

- Every `docs/PITFALLS.md` entry's `Test:` lands under `test/regressions/` and in
  TEST-PLAN.md's table. A recurrence of a recorded pitfall is a BLOCKER.

## Review bar (when spawned by /se-review)

- New route/branch without a test at the right layer = MAJOR; missing
  tenant-isolation or validation proof = BLOCKER; e2e added for a non-critical
  path = MINOR (over-testing is also a cost).
- **Backend coverage below 100% on the diff = BLOCKER**, and it is not yours (or
  any agent's) to waive — only the user's quoted approval clears it. Code written
  before its test (no red-test evidence in the flow) = MAJOR: TDD is the process,
  not just the artifact.
