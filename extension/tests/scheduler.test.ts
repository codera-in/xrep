import { describe, expect, it } from 'vitest';
import {
  computeNextDelayMinutes,
  isWithinActiveHours,
  msUntilNextActiveWindow,
  pickRandomTarget,
} from '../src/background/scheduler';

describe('scheduler', () => {
  it('checks same-day active hours correctly', () => {
    expect(isWithinActiveHours(new Date('2026-12-04T08:00:00'), 8, 23)).toBe(true);
    expect(isWithinActiveHours(new Date('2026-12-04T22:59:00'), 8, 23)).toBe(true);
    expect(isWithinActiveHours(new Date('2026-12-04T23:00:00'), 8, 23)).toBe(false);
    expect(isWithinActiveHours(new Date('2026-12-04T07:59:00'), 8, 23)).toBe(false);
  });

  it('checks overnight wrap-around active hours correctly', () => {
    expect(isWithinActiveHours(new Date('2026-12-04T23:30:00'), 22, 6)).toBe(true);
    expect(isWithinActiveHours(new Date('2026-12-04T03:00:00'), 22, 6)).toBe(true);
    expect(isWithinActiveHours(new Date('2026-12-04T12:00:00'), 22, 6)).toBe(false);
  });

  it('computes randomized delay within bounds', () => {
    const delay = computeNextDelayMinutes(
      { minDelayMinutes: 6, maxDelayMinutes: 18, activeHoursStart: 8, activeHoursEnd: 23 },
      { repliesSent: 10, todayTarget: 70 },
      new Date('2026-12-04T10:00:00'),
      () => 0.5,
    );
    expect(delay).toBeGreaterThanOrEqual(6);
    expect(delay).toBeLessThanOrEqual(18);
  });

  it('computes positive ms until next active window', () => {
    const ms = msUntilNextActiveWindow(new Date('2026-12-04T23:30:00'), 8, () => 0);
    expect(ms).toBeGreaterThan(8 * 3600 * 1000);
  });

  it('picks random search or community target', () => {
    const searchTarget = pickRandomTarget(
      { niches: ['#buildinpublic', 'AI agents'], communityUrls: [], discoverySource: 'search' },
      () => 0.1,
    );
    expect(searchTarget.type).toBe('search');
    expect(searchTarget.url).toContain('https://x.com/search?q=');
    expect(searchTarget.url).toContain('lang%3Aen');
    expect(searchTarget.url).toContain('f=live');

    const alreadyLang = pickRandomTarget(
      { niches: ['AI agents lang:en'], communityUrls: [], discoverySource: 'search' },
      () => 0.1,
    );
    expect(decodeURIComponent(alreadyLang.url)).not.toContain('lang:en lang:en');

    const communityTarget = pickRandomTarget(
      { niches: ['#buildinpublic'], communityUrls: ['https://x.com/i/communities/123'], discoverySource: 'search' },
      () => 0.1,
    );
    expect(communityTarget.type).toBe('community');
    expect(communityTarget.url).toBe('https://x.com/i/communities/123');

    const homeOnly = pickRandomTarget(
      { niches: ['#buildinpublic'], communityUrls: [], discoverySource: 'home' },
      () => 0.9,
    );
    expect(homeOnly.type).toBe('home');
    expect(homeOnly.url).toBe('https://x.com/home');

    const bothHome = pickRandomTarget(
      { niches: ['#buildinpublic'], communityUrls: [], discoverySource: 'both' },
      () => 0.2,
    );
    expect(bothHome.type).toBe('home');
  });
});
