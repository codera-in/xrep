import { beforeEach, describe, expect, it } from 'vitest';
import {
  addToQueue,
  appendLog,
  clearLogs,
  DEFAULT_CONFIG,
  ensureTodayStats,
  getActiveCooldownHandles,
  getCachedFollowerCount,
  getConfig,
  getLocalDateString,
  getLogs,
  getQueue,
  getRepliedTweetIds,
  randomIntInclusive,
  recordRepliedTweet,
  removeFromQueue,
  saveConfig,
  saveStats,
  setCachedFollowerCount,
} from '../src/shared/storage';

function installChromeStorageMock() {
  const store: Record<string, unknown> = {};
  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (keys: string | string[]) => {
          if (typeof keys === 'string') {
            return keys in store ? { [keys]: store[keys] } : {};
          }
          const out: Record<string, unknown> = {};
          for (const k of keys) {
            if (k in store) out[k] = store[k];
          }
          return out;
        },
        set: async (items: Record<string, unknown>) => {
          Object.assign(store, items);
        },
      },
    },
  };
  return store;
}

describe('storage', () => {
  beforeEach(() => {
    installChromeStorageMock();
  });

  it('keeps a model family, never a version: defaults to haiku and turns old IDs into their family', async () => {
    const initial = await getConfig();
    expect(initial.claudeModel).toBe('haiku');

    await saveConfig({ ...DEFAULT_CONFIG, claudeModel: 'claude-3-5-haiku-latest' });
    expect((await getConfig()).claudeModel).toBe('haiku');

    await saveConfig({ ...DEFAULT_CONFIG, claudeModel: 'claude-sonnet-4-5' });
    expect((await getConfig()).claudeModel).toBe('sonnet');
  });

  it('rolls over daily stats at new date and preserves existing day', async () => {
    const cfg = await getConfig();
    const day1 = new Date('2026-12-04T10:00:00');
    const st1 = await ensureTodayStats(cfg, day1);
    expect(st1.date).toBe(getLocalDateString(day1));
    expect(st1.todayTarget).toBeGreaterThanOrEqual(cfg.dailyTargetMin);
    expect(st1.todayTarget).toBeLessThanOrEqual(cfg.dailyTargetMax);

    st1.repliesSent = 5;
    await saveStats(st1);

    const sameDay = await ensureTodayStats(cfg, day1);
    expect(sameDay.repliesSent).toBe(5);

    const day2 = new Date('2026-12-05T08:00:00');
    const nextDay = await ensureTodayStats(cfg, day2);
    expect(nextDay.repliesSent).toBe(0);
    expect(nextDay.date).toBe(getLocalDateString(day2));
  });

  it('records replied tweets, manages cooldowns, and prunes old entries', async () => {
    const now = Date.now();
    await recordRepliedTweet('111', 'Alice', now);
    await recordRepliedTweet('111', 'Alice', now);
    await recordRepliedTweet('222', 'Bob', now - 20 * 24 * 3600 * 1000);

    const ids = await getRepliedTweetIds();
    expect(ids).toEqual(['111', '222']);

    const cooldowns = await getActiveCooldownHandles(48, now);
    expect(cooldowns).toEqual(['alice']);
  });

  it('appends, clears logs, and manages approval queue', async () => {
    await appendLog({
      id: 'log-1',
      timestamp: 1000,
      tweetId: 't1',
      tweetUrl: 'https://x.com/a/status/1',
      authorHandle: 'a',
      tweetSnippet: 'hi',
      replyText: 'hey',
      niche: '#buildinpublic',
      outcome: 'sent',
    });
    expect((await getLogs()).length).toBe(1);
    await clearLogs();
    expect((await getLogs()).length).toBe(0);

    await addToQueue({
      id: 'q1',
      createdAt: 1000,
      tweetId: 't2',
      tweetUrl: 'https://x.com/b/status/2',
      authorHandle: 'b',
      tweetText: 'hello',
      replyText: 'yo',
      niche: '#buildinpublic',
    });
    expect((await getQueue()).length).toBe(1);
    const removed = await removeFromQueue('q1');
    expect(removed?.id).toBe('q1');
    expect(await removeFromQueue('missing')).toBeUndefined();
  });

  it('caches follower counts with TTL and bounds', async () => {
    const now = Date.now();
    await setCachedFollowerCount('DevUser', 4200, now);
    expect(await getCachedFollowerCount('devuser', now + 1000)).toBe(4200);
    expect(await getCachedFollowerCount('devuser', now + 8 * 24 * 3600 * 1000)).toBeNull();
    expect(randomIntInclusive(10, 5, () => 0)).toBe(5);
  });
});
