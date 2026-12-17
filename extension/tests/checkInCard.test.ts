import { describe, expect, it, vi } from 'vitest';
import { checkInCardText } from '../src/shared/checkInCard';
import { saveCheckInStatus } from '../src/background/desktopBridge';

const now = new Date(2026, 11, 17, 21, 30);
const at = (h: number, m: number, dayOffset = 0) => new Date(2026, 11, 17 + dayOffset, h, m).getTime();
const base = { via: 'zernio', enabled: true, windowStart: '19:30', windowEnd: '21:30' };

describe('Daily Check-In card when posted through Zernio', () => {
  it('leaves the card alone when the check-in goes through Chrome or the Mac has not answered', () => {
    expect(checkInCardText(undefined, now)).toBeNull();
    expect(checkInCardText({ via: 'chrome' }, now)).toBeNull();
    expect(checkInCardText({ via: '' }, now)).toBeNull();
  });

  it('posted today: last time with link, next is tomorrow’s window', () => {
    const card = checkInCardText({ ...base, lastAt: at(21, 11), lastUrl: 'https://x.com/imsedhu/status/1', next: 'tomorrow' }, now);
    expect(card).toEqual({ last: 'Last: Today, 9:11 PM', next: 'Next: tomorrow, 7:30–9:30 PM', lastUrl: 'https://x.com/imsedhu/status/1' });
  });

  it('scheduled, not yet posted', () => {
    const card = checkInCardText({ ...base, lastAt: at(20, 47, -1), next: 'scheduled', nextAt: at(21, 40) }, now);
    expect(card?.last).toBe('Last: Yesterday, 8:47 PM');
    expect(card?.next).toBe('Next: today 9:40 PM (scheduled)');
  });

  it('a rest day, the window still to come, and switched off', () => {
    expect(checkInCardText({ ...base, next: 'rest' }, now)?.next).toBe('Next: rest day today, back tomorrow');
    expect(checkInCardText({ ...base, next: 'today' }, now)?.next).toBe('Next: today, 7:30–9:30 PM');
    expect(checkInCardText({ ...base, windowStart: '11:30', windowEnd: '13:00', next: 'today' }, now)?.next).toBe('Next: today, 11:30 AM–1:00 PM');
    expect(checkInCardText({ ...base, enabled: false }, now)?.next).toBe('Off');
    expect(checkInCardText({ ...base, lastAt: at(20, 5, -3), next: 'tomorrow' }, now)?.last).toBe('Last: Dec 14, 8:05 PM');
  });

  it('the desktop poll saves the Mac’s status, and keeps the old copy when the Mac has no /checkin', async () => {
    const store: Record<string, unknown> = {};
    vi.stubGlobal('chrome', { storage: { local: { set: async (o: Record<string, unknown>) => Object.assign(store, o) } } });
    const ok = vi.fn().mockResolvedValue({ ok: true, json: async () => ({ ...base, next: 'today' }) });
    await saveCheckInStatus(ok as unknown as typeof fetch);
    expect(String(ok.mock.calls[0][0])).toMatch(/127\.0\.0\.1:4789\/checkin$/);
    expect((store['xrep_checkin_status'] as { next: string }).next).toBe('today');

    await saveCheckInStatus(vi.fn().mockResolvedValue({ ok: false }) as unknown as typeof fetch);
    expect((store['xrep_checkin_status'] as { next: string }).next).toBe('today');
    vi.unstubAllGlobals();
  });
});
