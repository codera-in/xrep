import { describe, expect, it } from 'vitest';
import { filterTweet, parseCompactNumber } from '../src/content/scraper';
import type { TweetCandidate, TweetFilters } from '../src/shared/types';

const baseFilters: TweetFilters = {
  minLikes: 2,
  maxAgeHours: 24,
  minFollowers: 200,
  maxFollowers: 25000,
  authorCooldownHours: 48,
  blockedWords: ['giveaway', 'airdrop'],
  skipReplies: true,
};

const nowMs = Date.parse('2026-12-04T12:00:00Z');

const baseTweet: TweetCandidate = {
  tweetId: '1001',
  authorHandle: 'indiedev',
  authorName: 'Indie Dev',
  text: 'Just shipped v1 of our SaaS analytics dashboard! #buildinpublic',
  timestampIso: '2026-12-04T10:00:00Z',
  likeCount: 15,
  replyCount: 3,
  isPromoted: false,
  isReply: false,
  url: 'https://x.com/indiedev/status/1001',
};

describe('scraper filters', () => {
  it('parses compact numbers correctly', () => {
    expect(parseCompactNumber('42')).toBe(42);
    expect(parseCompactNumber('1.5K')).toBe(1500);
    expect(parseCompactNumber('2M')).toBe(2_000_000);
    expect(parseCompactNumber('')).toBe(0);
  });

  it('accepts a valid tweet', () => {
    expect(filterTweet(baseTweet, baseFilters, new Set(), new Set(), nowMs)).toBe(true);
  });

  it('leaves posts under 5 minutes old alone (X labels fast replies as spam)', () => {
    const at = (minutesAgo: number) => new Date(nowMs - minutesAgo * 60_000).toISOString();
    expect(filterTweet({ ...baseTweet, timestampIso: at(1) }, baseFilters, new Set(), new Set(), nowMs)).toBe(false);
    expect(filterTweet({ ...baseTweet, timestampIso: at(6) }, baseFilters, new Set(), new Set(), nowMs)).toBe(true);
  });

  it('rejects promoted, already-replied, cooldown, and blocked-word tweets', () => {
    expect(filterTweet({ ...baseTweet, isPromoted: true }, baseFilters, new Set(), new Set(), nowMs)).toBe(false);
    expect(filterTweet(baseTweet, baseFilters, new Set(['1001']), new Set(), nowMs)).toBe(false);
    expect(filterTweet(baseTweet, baseFilters, new Set(), new Set(['indiedev']), nowMs)).toBe(false);
    expect(
      filterTweet({ ...baseTweet, text: 'Free crypto giveaway!' }, baseFilters, new Set(), new Set(), nowMs),
    ).toBe(false);
    expect(
      filterTweet(
        { ...baseTweet, authorHandle: 'techjobberpod', authorName: 'Tech Jobber' },
        { ...baseFilters, blockedWords: ['job', 'hiring'] },
        new Set(),
        new Set(),
        nowMs,
      ),
    ).toBe(false);
  });

  it('rejects old tweets, low-like tweets, and non-English posts', () => {
    expect(
      filterTweet(
        { ...baseTweet, timestampIso: '2026-12-01T00:00:00Z' },
        baseFilters,
        new Set(),
        new Set(),
        nowMs,
      ),
    ).toBe(false);
    expect(filterTweet({ ...baseTweet, likeCount: 1 }, baseFilters, new Set(), new Set(), nowMs)).toBe(false);
    expect(
      filterTweet(
        { ...baseTweet, text: 'Wireshark الأداة التي اتفق مهندسي و خبراء #الشبكات' },
        baseFilters,
        new Set(),
        new Set(),
        nowMs,
      ),
    ).toBe(false);
  });

  it('rejects low-substance posts and accepts English posts with emojis', () => {
    expect(
      filterTweet(
        { ...baseTweet, text: 'Enjoy https://example.com/doc.pdf' },
        baseFilters,
        new Set(),
        new Set(),
        nowMs,
      ),
    ).toBe(false);
    expect(
      filterTweet(
        { ...baseTweet, text: 'Just shipped our new feature for founders 🚀🔥' },
        baseFilters,
        new Set(),
        new Set(),
        nowMs,
      ),
    ).toBe(true);
  });
});
