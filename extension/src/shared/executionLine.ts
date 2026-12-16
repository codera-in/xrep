/** Longest reason shown on a side panel line; the full text is in the hover title. */
export const SHORT_REASON_CHARS = 40;

/** The few failures that have a plain short name. Anything else is cut to SHORT_REASON_CHARS. */
const SHORT_REASONS: Array<[RegExp, string]> = [
  [/timed out/i, 'timed out'],
  [/composer did not open/i, 'composer did not open'],
  [/post button not found/i, 'post button missing'],
  [/rate|limit/i, 'rate limited'],
  [/logged out|log in/i, 'logged out'],
];

/** "timed out", or the message itself cut to SHORT_REASON_CHARS. */
export function shortReason(message: string): string {
  for (const [pattern, short] of SHORT_REASONS) if (pattern.test(message)) return short;
  const text = message.trim();
  return text.length > SHORT_REASON_CHARS ? `${text.slice(0, SHORT_REASON_CHARS - 1)}…` : text;
}

/** "10:45" in the viewer's 24-hour local time. */
function clock(timestamp: number): string {
  const d = new Date(timestamp);
  return `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}

/** The tail of a side panel result line: "· timed out · 10:45" for a failure, "· 10:43" for a success. */
export function executionDetail(e: { ok: boolean; message: string; timestamp: number }): string {
  const reason = e.ok ? '' : shortReason(e.message || 'no reason sent back');
  return reason ? `· ${reason} · ${clock(e.timestamp)}` : `· ${clock(e.timestamp)}`;
}
