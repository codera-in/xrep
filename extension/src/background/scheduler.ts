import type { DailyStats, ExtensionConfig } from '../shared/types';

export interface NavigationTarget {
  type: 'search' | 'community' | 'home';
  url: string;
  label: string;
}

/**
 * Checks whether `now` falls inside [startHour, endHour).
 * Supports overnight windows (e.g. startHour=22, endHour=6).
 */
export function isWithinActiveHours(now: Date, startHour: number, endHour: number): boolean {
  const h = now.getHours();
  if (startHour === endHour) return true; // 24h active
  if (startHour < endHour) {
    return h >= startHour && h < endHour;
  }
  return h >= startHour || h < endHour;
}

/**
 * Computes milliseconds until the next active window starts, plus a small random offset.
 */
export function msUntilNextActiveWindow(
  now: Date,
  startHour: number,
  randomFn = Math.random,
): number {
  const next = new Date(now);
  next.setHours(startHour, 0, 0, 0);
  if (next.getTime() <= now.getTime()) {
    next.setDate(next.getDate() + 1);
  }
  const jitterMs = Math.floor(randomFn() * 15 * 60 * 1000) + 60 * 1000;
  return next.getTime() - now.getTime() + jitterMs;
}

/**
 * Computes a randomized delay in minutes for the next scheduled run.
 * Includes occasional longer "natural break" pauses (10% chance) so timing is non-uniform.
 */
export function computeNextDelayMinutes(
  config: Pick<ExtensionConfig, 'minDelayMinutes' | 'maxDelayMinutes' | 'activeHoursStart' | 'activeHoursEnd'>,
  stats: Pick<DailyStats, 'repliesSent' | 'todayTarget'>,
  now = new Date(),
  randomFn = Math.random,
): number {
  const lo = Math.max(1, Math.min(config.minDelayMinutes, config.maxDelayMinutes));
  const hi = Math.max(lo, config.maxDelayMinutes);

  // Base random delay in [lo, hi]
  let delay = lo + randomFn() * (hi - lo);

  // Adaptive pacing: if we're behind pace for todayTarget within remaining active hours,
  // scale delay down toward idealPace (floored at 2m) so daily quota actually catches up.
  const remainingReplies = Math.max(0, stats.todayTarget - stats.repliesSent);
  if (remainingReplies > 0) {
    const remainingMinutes = estimateRemainingActiveMinutes(now, config.activeHoursStart, config.activeHoursEnd);
    if (remainingMinutes > 0) {
      const idealPace = remainingMinutes / remainingReplies;
      if (idealPace < delay) {
        delay = Math.max(2, idealPace * (0.75 + randomFn() * 0.4));
      }
    }
  }

  // 10% chance of a longer human-like break (1.4x to 1.9x)
  if (randomFn() < 0.1) {
    delay *= 1.4 + randomFn() * 0.5;
  }

  return Math.max(1, Math.round(delay * 10) / 10);
}

function estimateRemainingActiveMinutes(now: Date, startHour: number, endHour: number): number {
  if (!isWithinActiveHours(now, startHour, endHour)) return 0;
  const end = new Date(now);
  if (startHour < endHour) {
    end.setHours(endHour, 0, 0, 0);
  } else {
    if (now.getHours() >= startHour) {
      end.setDate(end.getDate() + 1);
    }
    end.setHours(endHour, 0, 0, 0);
  }
  return Math.max(0, (end.getTime() - now.getTime()) / 60000);
}

/**
 * Picks a random Home Timeline, Build in Public / niche search URL, or configured X Community URL.
 */
export function pickRandomTarget(
  config: Pick<ExtensionConfig, 'niches' | 'communityUrls' | 'discoverySource'>,
  randomFn = Math.random,
): NavigationTarget {
  const source = config.discoverySource ?? 'both';
  if (source === 'home' || (source === 'both' && randomFn() < 0.45)) {
    return { type: 'home', url: 'https://x.com/home', label: 'Home Timeline' };
  }

  const communities = config.communityUrls.map((u) => u.trim()).filter(Boolean);
  const niches = config.niches.map((n) => n.trim()).filter(Boolean);

  // 25% chance to visit a configured community URL if available
  if (communities.length > 0 && (niches.length === 0 || randomFn() < 0.25)) {
    const idx = Math.floor(randomFn() * communities.length);
    const url = communities[idx];
    return { type: 'community', url, label: 'Community' };
  }

  const pool = niches.length > 0 ? niches : ['#buildinpublic'];
  const niche = pool[Math.floor(randomFn() * pool.length)];
  const query = niche.includes('lang:') ? niche : `${niche} lang:en`;
  const encoded = encodeURIComponent(query);
  // Always prefer Latest (f=live) so posts are fresh and under 24h old
  const url = `https://x.com/search?q=${encoded}&src=typed_query&f=live`;

  return { type: 'search', url, label: niche };
}
