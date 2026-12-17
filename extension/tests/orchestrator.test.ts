import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  ALARM_NAME,
  approveQueuedPost,
  approveQueuedReply,
  DAILY_POST_ALARM_NAME,
  HANDSHAKE_ALARM_NAME,
  isCycleRunning,
  runCycle,
  runDailyPost,
  runFollowBackCycle,
  runFollowerSyncCycle,
  runHandshakeCycle,
  runMentionsCycle,
  runProductPostCycle,
  scheduleDailyPost,
  scheduleHandshake,
  scheduleNextRun,
} from '../src/background/orchestrator';
import { addToQueue, DEFAULT_CONFIG, getLogs, saveConfig, saveStats } from '../src/shared/storage';

function setupChromeEnv(options?: {
  scanResponse?: unknown;
  followerResponse?: unknown;
  postResponse?: unknown;
  composePageResponse?: unknown;
  publishResponse?: unknown;
  followBackResponse?: unknown;
  followerScanResponse?: unknown;
}) {
  const store: Record<string, unknown> = {};
  const alarms: Record<string, unknown> = {};
  const alarmListeners: Array<(a: { name: string }) => Promise<void> | void> = [];
  const messageListeners: Array<(msg: unknown, sender: unknown, sendResponse: (r: unknown) => void) => boolean | void> = [];
  const installListeners: Array<() => Promise<void> | void> = [];

  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (keys: string | string[]) => {
          if (typeof keys === 'string') return keys in store ? { [keys]: store[keys] } : {};
          const out: Record<string, unknown> = {};
          for (const k of keys) if (k in store) out[k] = store[k];
          return out;
        },
        set: async (items: Record<string, unknown>) => Object.assign(store, items),
      },
    },
    alarms: {
      clear: async (name: string) => {
        delete alarms[name];
        return true;
      },
      create: async (name: string, info: unknown) => {
        alarms[name] = info;
      },
      getAll: async () =>
        Object.entries(alarms).map(([name, info]) => ({ name, scheduledTime: (info as { when?: number })?.when ?? 0 })),
      onAlarm: {
        addListener: (fn: (a: { name: string }) => void) => alarmListeners.push(fn),
      },
    },
    tabs: {
      get: async (id: number) => ({ id, status: 'complete', url: 'https://x.com/home' }),
      update: async (id: number) => ({ id, status: 'complete' }),
      create: async () => ({ id: 99, status: 'complete' }),
      query: async () => [{ id: 88, status: 'complete' }],
      sendMessage: async (_tabId: number, msg: { type: string }) => {
        if (msg.type === 'SCAN_TWEETS' || msg.type === 'SCAN_MENTIONS') {
          return (
            options?.scanResponse ?? {
              ok: true,
              tweets: [
                {
                  tweetId: 't100',
                  authorHandle: 'indiebuilder',
                  authorName: 'Indie Builder',
                  text: 'Just launched our new AI SaaS MVP today! #buildinpublic',
                  timestampIso: new Date().toISOString(),
                  likeCount: 12,
                  replyCount: 2,
                  isPromoted: false,
                  isReply: false,
                  url: 'https://x.com/indiebuilder/status/t100',
                },
              ],
            }
          );
        }
        if (msg.type === 'GET_FOLLOWER_COUNT') {
          return options?.followerResponse ?? { ok: true, followers: 3500 };
        }
        if (msg.type === 'POST_REPLY') {
          return options?.postResponse ?? { ok: true };
        }
        if (msg.type === 'POST_REPLY_COMPOSE_PAGE') {
          return options?.composePageResponse ?? { ok: true };
        }
        if (msg.type === 'PUBLISH_POST') {
          return options?.publishResponse ?? { ok: true };
        }
        if (msg.type === 'FOLLOW_BACK_FOLLOWERS') {
          return options?.followBackResponse ?? { ok: true, followedHandles: ['alice', 'bob'] };
        }
        if (msg.type === 'SCAN_FOLLOWERS') {
          return options?.followerScanResponse ?? { ok: true, handles: ['alice', 'bob'], complete: true };
        }
        return { ok: true };
      },
    },
    runtime: {
      getPlatformInfo: (cb?: () => void) => cb?.(),
      onInstalled: { addListener: (fn: () => void) => installListeners.push(fn) },
      onMessage: { addListener: (fn: (m: unknown, s: unknown, sr: (r: unknown) => void) => boolean) => messageListeners.push(fn) },
    },
  };

  return { store, alarms, alarmListeners, messageListeners, installListeners };
}

describe('orchestrator & background', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it('schedules next run and daily post when enabled', async () => {
    const { alarms } = setupChromeEnv();
    const cfg = {
      ...DEFAULT_CONFIG,
      enabled: true,
      activeHoursStart: 0,
      activeHoursEnd: 23,
      dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true },
    };
    await saveConfig(cfg);
    await scheduleNextRun(cfg);
    await scheduleDailyPost(cfg);
    expect(alarms[ALARM_NAME]).toBeDefined();
    expect(alarms[DAILY_POST_ALARM_NAME]).toBeDefined();
  });

  it('runs a full reply cycle with Jev + Claude Haiku + follower check', { timeout: 20000 }, async () => {
    setupChromeEnv();
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      mode: 'auto',
      anthropicKeySaved: true,
      typesafeKeySaved: true,
      activeHoursStart: 0,
      activeHoursEnd: 23,
    });

    vi.stubGlobal(
      'fetch',
      vi.fn().mockImplementation(async (url: string) => {
        if (url.includes('/jev/systemone')) {
          return {
            ok: true,
            json: async () => ({
              answers: {
                is_relevant: { noul: 0.91 },
                post_intent: { choice: 'build_in_public', confidence: 0.88 },
                reply_quality: { score: 2, confidence: 0.9 },
                virality_potential: { score: 2, confidence: 0.8 },
              },
            }),
          };
        }
        return {
          ok: true,
          json: async () => ({
            content: [{ type: 'text', text: 'congrats on shipping the mvp 🚀' }],
          }),
        };
      }),
    );

    expect(isCycleRunning()).toBe(false);
    await runCycle('manual');
    const logs = await getLogs();
    expect(logs[0].outcome).toBe('sent');
    expect(logs[0].filterDetails).toContain('Jev: noul=0.91');
  });

  it('pauses safely on X challenge or rate limit', async () => {
    setupChromeEnv({
      scanResponse: { ok: false, reason: 'challenge', message: 'CAPTCHA detected' },
    });
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
    });
    await runCycle('manual');
    const logs = await getLogs();
    expect(logs.length).toBe(0);
  });

  it('runs daily post, mentions cycle, follow-back cycle, and approval queue', { timeout: 25000 }, async () => {
    setupChromeEnv();
    await saveConfig({
      ...DEFAULT_CONFIG,
      anthropicKeySaved: true,
      dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true, varyWithClaude: true },
      engagement: {
        replyToMentionsEnabled: true,
        maxMentionRepliesPerDay: 20,
        followBackEnabled: true,
        maxFollowBacksPerDay: 12,
      },
    });

    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({ content: [{ type: 'text', text: 'hey happy to connect 🙌' }] }),
      }),
    );

    const dailyRes = await runDailyPost('manual');
    expect(dailyRes.ok).toBe(true);

    const mentionRes = await runMentionsCycle();
    expect(mentionRes.ok).toBe(true);

    const followRes = await runFollowBackCycle();
    expect(followRes.ok).toBe(true);

    await addToQueue({
      id: 'q-approve',
      createdAt: Date.now(),
      tweetId: 't999',
      tweetUrl: 'https://x.com/u/status/t999',
      authorHandle: 'u',
      tweetText: 'building in public!',
      replyText: 'awesome work 🚀',
      niche: '#buildinpublic',
    });
    const approved = await approveQueuedReply('q-approve');
    expect(approved.ok).toBe(true);

    const logs = await getLogs();
    expect(logs.length).toBeGreaterThanOrEqual(4);
  });

  it('skips off-topic posts when Jev returns low noul', { timeout: 15000 }, async () => {
    setupChromeEnv();
    await saveConfig({
      ...DEFAULT_CONFIG,
      anthropicKeySaved: true,
      typesafeKeySaved: true,
    });
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({
          answers: {
            is_relevant: { noul: 0.1 },
            post_intent: { choice: 'off_topic', confidence: 0.9 },
            reply_quality: { score: 0, confidence: 0.9 },
            virality_potential: { score: 0, confidence: 0.9 },
          },
        }),
      }),
    );
    await runCycle('manual');
    const logs = await getLogs();
    expect(logs[0].outcome).toBe('skipped');
  });

  it('handles background/index.ts runtime messages and alarms', async () => {
    const { alarms, alarmListeners, messageListeners, installListeners } = setupChromeEnv();
    await saveConfig({ ...DEFAULT_CONFIG, enabled: true, dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true } });
    await saveStats({
      date: '2026-12-05',
      todayTarget: 25,
      repliesSent: 0,
      mentionRepliesSent: 0,
      followBacksSent: 0,
      handshakesSent: 0,
      status: 'running',
    });

    await import('../src/background/index');
    for (const fn of installListeners) await fn();

    const callMsg = (msg: unknown) =>
      new Promise<unknown>((resolve) => {
        messageListeners[0](msg, {}, resolve);
      });

    const state = (await callMsg({ type: 'GET_STATE' })) as { stats: { status: string } };
    expect(state.stats.status).toBe('idle');

    // "Next" times come from the real alarms, even after a cycle saved stats without them.
    alarms['xrep_handshake'] = { when: 1_900_000_000_000 };
    const withAlarm = (await callMsg({ type: 'GET_STATE' })) as { stats: { nextHandshakeAt?: number } };
    expect(withAlarm.stats.nextHandshakeAt).toBe(1_900_000_000_000);

    // Approved posts are collected by the desktop poll; it must exist, and survive automation being off.
    expect(alarms['xrep_desktop_poll']).toBeDefined();
    await callMsg({ type: 'SET_ENABLED', enabled: false });
    await callMsg({ type: 'GET_STATE' });
    expect(alarms['xrep_desktop_poll']).toBeDefined();
    await callMsg({ type: 'CONFIG_UPDATED' });
    await callMsg({ type: 'DISCARD_QUEUED', id: 'nonexistent' });
    await callMsg({ type: 'TEST_API_KEY', apiKey: 'k', model: 'm' });
    await callMsg({ type: 'TEST_JEV_KEY', apiKey: 'k' });
    await callMsg({ type: 'RUN_NOW' });
    await callMsg({ type: 'RUN_DAILY_POST_NOW' });
    await callMsg({ type: 'RUN_MENTIONS_NOW' });
    await callMsg({ type: 'RUN_FOLLOW_BACK_NOW' });
    await callMsg({ type: 'APPROVE_QUEUED', id: 'missing' });
    for (const fn of alarmListeners) {
      await fn({ name: ALARM_NAME });
      await fn({ name: DAILY_POST_ALARM_NAME });
    }
  });

  it('queues replies in approval mode and simulates in dry_run mode', async () => {
    setupChromeEnv();
    await saveConfig({
      ...DEFAULT_CONFIG,
      mode: 'approval',
      anthropicKeySaved: true,
    });
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({ content: [{ type: 'text', text: 'queued reply 🙌' }] }),
      }),
    );
    await runCycle('manual');
    let logs = await getLogs();
    expect(logs[0].outcome).toBe('queued');

    await saveConfig({
      ...DEFAULT_CONFIG,
      mode: 'dry_run',
      anthropicKeySaved: true,
    });
    await runCycle('manual');
    logs = await getLogs();
    expect(logs[0].outcome).toBe('dry_run');
  });

  it('skips when Haiku returns SKIP or follower count is outside range', async () => {
    setupChromeEnv({ followerResponse: { ok: true, followers: 900000 } });
    await saveConfig({
      ...DEFAULT_CONFIG,
      analyticsEnabled: true, // follower-range filter is an analytics feature; off by default
      anthropicKeySaved: true,
    });
    await runCycle('manual');
    let logs = await getLogs();
    expect(logs[0].outcome).toBe('skipped');

    setupChromeEnv({ followerResponse: { ok: true, followers: 2000 } });
    await saveConfig({
      ...DEFAULT_CONFIG,
      analyticsEnabled: true,
      anthropicKeySaved: true,
    });
    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({ content: [{ type: 'text', text: 'SKIP' }] }),
      }),
    );
    await runCycle('manual');
    logs = await getLogs();
    expect(logs[0].outcome).toBe('skipped');
  });

  it('handles empty scan, post failure, daily cap, and 4-5 days/week skip', async () => {
    setupChromeEnv({ scanResponse: { ok: true, tweets: [] } });
    await saveConfig({ ...DEFAULT_CONFIG, enabled: true, anthropicKeySaved: true, activeHoursStart: 0, activeHoursEnd: 23 });
    await runCycle('manual');

    setupChromeEnv({ postResponse: { ok: false, reason: 'rate_limited', message: 'Rate limited' } });
    await saveConfig({ ...DEFAULT_CONFIG, enabled: true, anthropicKeySaved: true, activeHoursStart: 0, activeHoursEnd: 23 });
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue({ ok: true, json: async () => ({ content: [{ type: 'text', text: 'hi 🙌' }] }) }));
    await runCycle('manual');

    const today = new Date().toISOString().slice(0, 10);
    await saveStats({
      date: today,
      todayTarget: 5,
      repliesSent: 5,
      mentionRepliesSent: 0,
      followBacksSent: 0,
      handshakesSent: 0,
      recentDailyPostDates: ['2026-12-01', '2026-12-02', '2026-12-03', '2026-12-04', '2026-12-05'],
      status: 'idle',
    });
    await saveConfig({ ...DEFAULT_CONFIG, enabled: true, dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true } });
    await runCycle('alarm');
    const dailySkip = await runDailyPost('alarm');
    expect(dailySkip.ok).toBe(true);
  });

  it('covers alarm mention/follow-back rolls, missing key, and empty mentions/follow-back', async () => {
    setupChromeEnv();
    await saveConfig({ ...DEFAULT_CONFIG, enabled: true, anthropicKeySaved: false });
    await runCycle('manual');

    setupChromeEnv({ scanResponse: { ok: true, tweets: [] }, followBackResponse: { ok: true, followedHandles: [] } });
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      activeHoursStart: 0,
      activeHoursEnd: 23,
      engagement: { replyToMentionsEnabled: true, maxMentionRepliesPerDay: 20, followBackEnabled: true, maxFollowBacksPerDay: 12 },
    });
    const mRes = await runMentionsCycle();
    expect(mRes.ok).toBe(true);
    const fRes = await runFollowBackCycle();
    expect(fRes.ok).toBe(true);

    vi.spyOn(Math, 'random').mockReturnValue(0.1);
    await runCycle('alarm');
    vi.spyOn(Math, 'random').mockReturnValue(0.3);
    await runCycle('alarm');
  });

  it('covers outside-active-hours, empty daily template, and error/cap branches', async () => {
    const h = new Date().getHours();
    setupChromeEnv({
      scanResponse: { ok: false, reason: 'challenge', message: 'CAPTCHA' },
      publishResponse: { ok: false, reason: 'error', message: 'Composer error' },
      followBackResponse: { ok: false, reason: 'rate_limited', message: 'Follow limit' },
      postResponse: { ok: false, reason: 'error', message: 'Send failed' },
    });
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      activeHoursStart: (h + 2) % 24,
      activeHoursEnd: (h + 4) % 24,
      dailyPost: { ...DEFAULT_CONFIG.dailyPost, template: '' },
    });
    await runCycle('alarm');
    expect((await runDailyPost('manual')).ok).toBe(false);

    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      dailyPost: { ...DEFAULT_CONFIG.dailyPost, template: 'Hello builders 🚀', varyWithClaude: false },
    });
    expect((await runDailyPost('manual')).ok).toBe(false);
    expect((await runMentionsCycle()).ok).toBe(false);
    expect((await runFollowBackCycle()).ok).toBe(false);
    expect((await approveQueuedReply('does-not-exist')).ok).toBe(false);

    await addToQueue({
      id: 'q-fail',
      createdAt: Date.now(),
      tweetId: 't-fail',
      tweetUrl: 'https://x.com/u/status/t-fail',
      authorHandle: 'u',
      tweetText: 'hi',
      replyText: 'yo',
      niche: '#buildinpublic',
    });
    expect((await approveQueuedReply('q-fail')).ok).toBe(false);

    // Hit daily mention & follow-back caps + reuseBackgroundTab=false
    await saveStats({
      date: new Date().toISOString().slice(0, 10),
      todayTarget: 20,
      repliesSent: 0,
      mentionRepliesSent: 20,
      followBacksSent: 12,
      handshakesSent: 0,
      status: 'idle',
    });
    expect((await runMentionsCycle()).ok).toBe(true);
    expect((await runFollowBackCycle()).ok).toBe(true);

    (chrome.tabs.query as unknown) = async () => [];
    await saveConfig({ ...DEFAULT_CONFIG, reuseBackgroundTab: false, anthropicKeySaved: true });
    await runCycle('manual');
  });

  it('runs handshake track, enforces inter-track spacing, and triggers escape plan on rate limit', async () => {
    const { alarms, store } = setupChromeEnv();
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      // Equal start and end means active all day, so the test does not fail between 23:00 and midnight.
      activeHoursStart: 0,
      activeHoursEnd: 0,
      handshake: { ...DEFAULT_CONFIG.handshake, enabled: true, followOnConnect: true },
    });

    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({ content: [{ type: 'text', text: 'hey! building officekit.app from india 🚀' }] }),
      }),
    );

    const hsRes = await runHandshakeCycle('manual');
    expect(hsRes.ok).toBe(true);
    expect(hsRes.message).toContain('Followed');

    const statsAfter = store['xrep_stats'] as { lastHandshakeAt?: number; lastAnyActionAt?: number };
    expect(statsAfter.lastHandshakeAt).toBeDefined();
    expect(statsAfter.lastAnyActionAt).toBeDefined();

    // Inter-track spacing defers alarm run when lastAnyActionAt is just now
    await scheduleHandshake();
    expect(alarms[HANDSHAKE_ALARM_NAME]).toBeDefined();
    const deferred = await runHandshakeCycle('alarm');
    expect(deferred.message).toContain('spacing');

    // Escape plan on rate_limited clears all alarms and disables both enabled & handshake.enabled
    const { store: rlStore } = setupChromeEnv({ postResponse: { ok: false, reason: 'rate_limited', message: 'Rate limit hit' } });
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      handshake: { ...DEFAULT_CONFIG.handshake, enabled: true },
    });
    const rateLimited = await runHandshakeCycle('manual');
    expect(rateLimited.ok).toBe(false);
    expect((rlStore['xrep_config'] as { enabled: boolean; handshake: { enabled: boolean } }).enabled).toBe(false);
    // The pause switches Automation off only; the owner's Handshake switch stays as it was.
    expect((rlStore['xrep_config'] as { enabled: boolean; handshake: { enabled: boolean } }).handshake.enabled).toBe(true);
    expect((rlStore['xrep_stats'] as { cooldownUntil?: number }).cooldownUntil).toBeGreaterThan(Date.now());
  });

  // One case for EVERY place XRep replies. The compose-page fallback once lived in auto-replies only,
  // and Handshake, Mentions and approving a queued reply failed whenever XRep's window was covered.
  // A new reply path must be added to this table.
  describe.each([
    ['auto-reply', async () => { await runCycle('manual'); }, (s: Record<string, unknown>) => (s['xrep_stats'] as { repliesSent: number }).repliesSent],
    ['handshake', async () => { await runHandshakeCycle('manual'); }, (s: Record<string, unknown>) => (s['xrep_stats'] as { handshakesSent: number }).handshakesSent],
    ['mentions', async () => { await runMentionsCycle('manual'); }, (s: Record<string, unknown>) => (s['xrep_stats'] as { mentionRepliesSent: number }).mentionRepliesSent],
    ['queued reply', async () => {
      await addToQueue({ id: 'q1', createdAt: Date.now(), tweetId: 't1', tweetUrl: 'https://x.com/u/status/t1',
        authorHandle: 'u', tweetText: 'building', replyText: 'nice', niche: '#buildinpublic' });
      await approveQueuedReply('q1');
    }, (s: Record<string, unknown>) => (s['xrep_stats'] as { repliesSent: number }).repliesSent],
  ])('%s: reply box under the post not drawn (covered window)', (_name, run, sentCount) => {
    async function setup(composePageResponse?: unknown) {
      const env = setupChromeEnv({
        postResponse: { ok: false, message: 'Reply composer did not open (post page; page hidden; text boxes: none).' },
        composePageResponse,
      });
      await saveConfig({
        ...DEFAULT_CONFIG,
        enabled: true,
        anthropicKeySaved: true,
        handshake: { ...DEFAULT_CONFIG.handshake, enabled: true },
        engagement: { ...DEFAULT_CONFIG.engagement, replyToMentionsEnabled: true },
      });
      vi.stubGlobal('fetch', vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({ content: [{ type: 'text', text: 'building easydp.in for dpdp compliance, what are you shipping?' }] }),
      }));
      const urls: string[] = [];
      const realUpdate = chrome.tabs.update as (i: number, p: unknown) => Promise<unknown>;
      (chrome.tabs.update as unknown) = async (id: number, props: { url?: string }) => {
        if (props.url) urls.push(props.url);
        return realUpdate(id, props);
      };
      return { ...env, urls };
    }

    it('replies from X’s compose page instead', async () => {
      const { store, urls } = await setup();
      await run();
      expect(urls.some((u) => u.startsWith('https://x.com/intent/post?in_reply_to='))).toBe(true);
      expect(sentCount(store)).toBe(1);
    });

    it('when that fails too, the failure is visible and nothing is lost', async () => {
      const { store } = await setup({ ok: false, message: 'Compose page did not load.' });
      await run();
      expect(sentCount(store)).toBe(0);
      const failedLog = (await getLogs()).some((l) => l.outcome === 'failed');
      const stillQueued = JSON.stringify(store).includes('"id":"q1"');
      expect(failedLog || stillQueued).toBe(true);
    });
  });

  it('handshake replies from the compose page when the reply box under the post is not drawn', async () => {
    const { store } = setupChromeEnv({ postResponse: { ok: false, message: 'Reply composer did not open (page hidden).' } });
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      handshake: { ...DEFAULT_CONFIG.handshake, enabled: true },
    });
    vi.stubGlobal('fetch', vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ content: [{ type: 'text', text: 'hey! building easydp.in for dpdp compliance' }] }),
    }));
    const updated: string[] = [];
    const realUpdate = chrome.tabs.update;
    (chrome.tabs.update as unknown) = async (id: number, props: { url?: string }) => {
      if (props.url) updated.push(props.url);
      return (realUpdate as (i: number, p: unknown) => Promise<unknown>)(id, props);
    };

    const res = await runHandshakeCycle('manual');
    expect(res.ok).toBe(true);
    expect(updated.some((u) => u.startsWith('https://x.com/intent/post?in_reply_to='))).toBe(true);
    expect((store['xrep_stats'] as { handshakesSent: number }).handshakesSent).toBe(1);
  });

  it('records a failed handshake post, marks the post as tried, and tells the Mac log', async () => {
    const { store } = setupChromeEnv({
      postResponse: { ok: false, message: 'Reply composer did not open.' },
      composePageResponse: { ok: false, message: 'Compose page did not load.' },
    });
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      handshake: { ...DEFAULT_CONFIG.handshake, enabled: true },
    });
    const fetchMock = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ content: [{ type: 'text', text: 'hey! building easydp.in for dpdp compliance' }] }),
    });
    vi.stubGlobal('fetch', fetchMock);

    const res = await runHandshakeCycle('manual');
    expect(res.ok).toBe(false);

    // Visible in Recent Activity with X's reason, instead of vanishing.
    const failed = (await getLogs()).find((l) => l.outcome === 'failed' && l.niche === 'Handshake');
    expect(failed?.error).toContain('Reply composer did not open');
    // Marked as tried, so the next run picks a different post.
    expect(JSON.stringify(store['xrep_replied_tweets'] ?? store)).toContain(failed?.tweetId ?? 'missing');
    expect((store['xrep_stats'] as { statusMessage?: string }).statusMessage).toContain('Handshake to @');
    // The outcome reaches the Mac log.
    const telemetry = fetchMock.mock.calls.find(([url, init]) =>
      String(url).endsWith('/telemetry') && String((init as RequestInit)?.body).includes('track:handshake'));
    expect(String((telemetry?.[1] as RequestInit)?.body)).toContain('failed');
  });

  it('syncs follower snapshot and computes new followers & unfollowers with partial-scan guard', async () => {
    const { store } = setupChromeEnv({
      followerScanResponse: { ok: true, handles: ['alice', 'bob'], complete: true },
    });
    await saveConfig({
      ...DEFAULT_CONFIG,
      analyticsEnabled: true, // analytics is off by default; this test covers the feature when on
      xHandle: '@sedhu_dev',
      engagement: { ...DEFAULT_CONFIG.engagement, followerSyncEnabled: true },
    });

    const baseRes = await runFollowerSyncCycle('manual');
    expect(baseRes.ok).toBe(true);
    expect(baseRes.message).toContain('Baseline saved: 2');

    // Second complete sync: alice unfollowed, carol followed
    (chrome.tabs.sendMessage as unknown) = async (_tabId: number, msg: { type: string }) => {
      if (msg.type === 'SCAN_FOLLOWERS') {
        return { ok: true, handles: ['bob', 'carol'], complete: true };
      }
      return { ok: true };
    };
    const diffRes = await runFollowerSyncCycle('manual');
    expect(diffRes.ok).toBe(true);
    expect(diffRes.message).toContain('+1 new, -1 unfollowed');
    const tracker = store['xrep_follower_tracker'] as {
      snapshot: string[];
      history: Array<{ newFollowers: string[]; unfollowers: string[]; complete: boolean }>;
    };
    expect(tracker.history[0].newFollowers).toEqual(['carol']);
    expect(tracker.history[0].unfollowers).toEqual(['alice']);

    // Partial scan: dave added, no false unfollowers
    (chrome.tabs.sendMessage as unknown) = async (_tabId: number, msg: { type: string }) => {
      if (msg.type === 'SCAN_FOLLOWERS') {
        return { ok: true, handles: ['bob', 'dave'], complete: false };
      }
      return { ok: true };
    };
    const partialRes = await runFollowerSyncCycle('manual');
    expect(partialRes.ok).toBe(true);
    expect(partialRes.message).toContain('+1 new, -0 unfollowed');
    expect(partialRes.message).toContain('partial scan');
    const afterPartial = store['xrep_follower_tracker'] as { snapshot: string[] };
    expect(afterPartial.snapshot).toEqual(['bob', 'carol', 'dave']);
  });

  it('queues product post drafts and approves them for publishing, plus runs Reply Radar', async () => {
    const { store } = setupChromeEnv();
    await saveConfig({
      ...DEFAULT_CONFIG,
      anthropicKeySaved: true,
      productPosts: {
        ...DEFAULT_CONFIG.productPosts!,
        enabled: true,
        publishMode: 'approval',
        bridgeUrl: '',
        productsText: 'XRep: MV3 Chrome extension for X',
      },
    });

    vi.stubGlobal(
      'fetch',
      vi.fn().mockResolvedValue({
        ok: true,
        json: async () => ({
          content: [
            {
              type: 'text',
              text: JSON.stringify({
                title: 'Why passive GraphQL beats DOM',
                postText: 'Long-form breakdown on passive GraphQL interception in Chrome MV3.',
              }),
            },
          ],
        }),
      }),
    );

    const draftRes = await runProductPostCycle('manual', 'morning_tech', 'breakdown');
    expect(draftRes.ok).toBe(true);
    expect(draftRes.post?.driver).toBe('Bookmarks + Follows');

    const postQueue = store['xrep_post_queue'] as Array<{ id: string }>;
    expect(postQueue.length).toBe(1);

    const pubRes = await approveQueuedPost(postQueue[0].id);
    expect(pubRes.ok).toBe(true);
    expect((store['xrep_post_queue'] as Array<unknown>).length).toBe(0);
    expect((store['xrep_stats'] as { productPostsSent?: number }).productPostsSent).toBe(1);

    const { runStudioAgentWithCandidates } = await import('../src/background/studio');
    const radarRes = await runStudioAgentWithCandidates('reply_radar', async () => [
      {
        tweetId: 't1',
        authorHandle: 'bigfounder',
        authorName: 'Big Founder',
        text: 'Shipping our new AI product today!',
        timestampIso: new Date().toISOString(),
        likeCount: 40,
        replyCount: 5,
        isPromoted: false,
        isReply: false,
        url: 'https://x.com/bigfounder/status/t1',
        authorFollowers: 1500,
      },
    ]);
    expect(radarRes.ok).toBe(true);
    expect(radarRes.report?.items[0].title).toContain('@bigfounder');
  });
});

describe('daily check-in through Zernio', () => {
  it('Chrome never posts the check-in when it goes through Zernio', async () => {
    const { store, alarms } = setupChromeEnv();
    const fetchMock = vi.fn();
    vi.stubGlobal('fetch', fetchMock);
    await saveConfig({
      ...DEFAULT_CONFIG,
      enabled: true,
      anthropicKeySaved: true,
      dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true, template: 'Hello builders', via: 'zernio' },
    });
    const res = await runDailyPost('manual');
    expect(res.ok).toBe(true);
    expect(res.message).toContain('Zernio');
    expect(fetchMock).not.toHaveBeenCalled();
    expect(DAILY_POST_ALARM_NAME in alarms).toBe(false);
    expect((store['xrep_stats'] as { nextDailyPostAt?: number }).nextDailyPostAt).toBeUndefined();
  });
});
