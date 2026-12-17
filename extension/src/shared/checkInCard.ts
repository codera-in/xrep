/**
 * The Daily Check-In card when the Mac app posts it through Zernio. The times come from the Mac
 * (GET /checkin, saved by the desktop poll); Chrome's own check-in timer is unused in that mode and
 * used to show "Last: Dec 15 · Next: Pending" while check-ins went out every day (Dec 17 2026).
 */
export const CHECKIN_STATUS_KEY = 'xrep_checkin_status';

export interface CheckInStatus {
  via?: string;
  enabled?: boolean;
  windowStart?: string;
  windowEnd?: string;
  lastAt?: number;
  lastUrl?: string;
  next?: 'scheduled' | 'today' | 'tomorrow' | 'rest';
  nextAt?: number;
}

export interface CheckInCardText {
  last: string;
  next: string;
  lastUrl?: string;
}

/** "19:30" → "7:30 PM". */
function clock(hhmm: string | undefined, fallback: string): string {
  const m = /^(\d{1,2}):(\d{2})$/.exec(hhmm ?? '') ?? /^(\d{1,2}):(\d{2})$/.exec(fallback)!;
  const d = new Date(2000, 0, 1, Number(m[1]), Number(m[2]));
  return d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
}

function dayAndTime(ts: number, now: Date): string {
  const d = new Date(ts);
  const time = d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
  if (d.toDateString() === now.toDateString()) return `Today, ${time}`;
  const yesterday = new Date(now);
  yesterday.setDate(now.getDate() - 1);
  if (d.toDateString() === yesterday.toDateString()) return `Yesterday, ${time}`;
  return `${d.toLocaleDateString('en-US', { month: 'short', day: 'numeric' })}, ${time}`;
}

/** Null when the check-in does not go through Zernio: the card then stays as it was. */
export function checkInCardText(status: CheckInStatus | undefined, now: Date = new Date()): CheckInCardText | null {
  if (!status || status.via !== 'zernio') return null;
  const last = status.lastAt ? `Last: ${dayAndTime(status.lastAt, now)}` : 'Last: —';
  if (status.enabled === false) return { last, next: 'Off', lastUrl: status.lastUrl };
  const from = clock(status.windowStart, '19:30');
  const to = clock(status.windowEnd, '21:30');
  // "7:30–9:30 PM" when both are PM (or both AM), else "11:30 AM–1:00 PM".
  const window = from.slice(-2) === to.slice(-2) ? `${from.slice(0, -3)}–${to}` : `${from}–${to}`;
  let next: string;
  switch (status.next) {
    case 'scheduled': {
      const at = status.nextAt ? new Date(status.nextAt) : undefined;
      const time = at?.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' }) ?? '';
      const day = at && at.toDateString() !== now.toDateString() ? 'tomorrow' : 'today';
      next = `Next: ${day} ${time} (scheduled)`;
      break;
    }
    case 'today':
      next = `Next: today, ${window}`;
      break;
    case 'rest':
      next = 'Next: rest day today, back tomorrow';
      break;
    default:
      next = `Next: tomorrow, ${window}`;
  }
  return { last, next, lastUrl: status.lastUrl };
}
