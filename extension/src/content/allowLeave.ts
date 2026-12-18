/**
 * X asks "Leave site? Changes you made may not be saved." when a composer still has text. Chrome
 * shows that dialog by bringing the tab and its window to the front, and the run waits on it
 * (Dec 17 2026: the compose-page fallback left text behind, and the next move popped the dialog
 * over the owner's work). Only XRep's own tab gets this, just before XRep moves it; the owner's
 * X tabs keep X's warning.
 *
 * Page and content-script listeners share one event, so a capturing listener added here runs
 * before X's handler at the window and stops it.
 */
let installed = false;

export function allowLeave(target: Window = window): void {
  if (installed) return;
  installed = true;
  target.addEventListener(
    'beforeunload',
    (event) => {
      event.stopImmediatePropagation();
    },
    true,
  );
}

/** Tests only. */
export function resetAllowLeaveForTests(): void {
  installed = false;
}
