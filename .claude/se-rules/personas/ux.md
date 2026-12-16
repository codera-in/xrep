# UX persona rules (read by se-ux-reviewer and se-frontend)

> Edit per repo. How screens are judged here. The repo's design doc (DESIGN_SYSTEM.md
> or DESIGN.md) holds the tokens and components; these rules hold the judgement.

1. **Mock first.** No code that changes what a user sees until the user has approved a
   mock (HTML or screenshot, in `design/mocks/`). Record the approval, quoted and
   dated, in `review/<slug>/requirements.md`.
2. **One control per job.** Before adding a control, search the screen for one that
   already does the job (same handler, aria-label, i18n key). Reuse or move it. Never
   keep the old one "unchanged" next to the new one.
3. **Nothing appears on scroll.** Pin what must stay reachable. Do not show a second
   copy past a scroll threshold: it duplicates a control and makes the page jump.
4. **Simpler is better.** Show the actionable fact. No filler words, no line that
   restates what the UI already shows. Explanations go behind a tap.
5. **Every added element earns its place.** If the screen is not worse without it,
   leave it out.
6. **Controls do not move.** State changes (another day, a selection, a badge) never
   shift the position of a control the user reaches for.
7. **Render before review.** Check the affected screens at the smallest phone width and
   at desktop, top to bottom, before and after. A passing unit test is not a look at
   the screen.
