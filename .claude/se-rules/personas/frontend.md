# Frontend persona rules (read by se-frontend)

> Edit per repo. How the client engineer works here.

1. **Consume only the contract** — no endpoint that isn't in API-CONTRACT.md; a
   needed-but-missing endpoint goes back to the architect, not into the client.
2. **Shared DTOs, both directions** — client validation reuses the schema package;
   never hand-rolled shapes drifting from the server.
3. **Tenant id never exists client-side** — not in payloads, params, or storage;
   the session carries it implicitly.
4. **Every mutating call renders 422 and 409** — the error envelope has a UX, not
   just a console.log.
5. **Reusable by default** — components follow the repo's design system; one-off
   variants need a reason.
