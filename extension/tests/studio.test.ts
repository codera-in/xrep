import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  composeContextSummary,
  fetchBridgeContext,
  runHookLab,
  expandHookToPost,
  runStudioAgentWithCandidates,
  testBridgeConnection,
} from '../src/background/studio';
import { DEFAULT_CONFIG, saveConfig } from '../src/shared/storage';

function setupStorage() {
  const store: Record<string, unknown> = {};
  (globalThis as Record<string, unknown>).chrome = {
    storage: {
      local: {
        get: async (keys: string | string[]) => {
          if (typeof keys === 'string') return { [keys]: store[keys] };
          const out: Record<string, unknown> = {};
          for (const k of keys) out[k] = store[k];
          return out;
        },
        set: async (items: Record<string, unknown>) => Object.assign(store, items),
      },
    },
  };
  return store;
}

describe('studio & bridge client', () => {
  beforeEach(() => {
    vi.restoreAllMocks();
  });

  it('fetches bridge context, tests bridge health, and composes context summaries', async () => {
    const okFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        ok: true,
        reposFound: 2,
        sessionsFound: 4,
        repos: [{ name: 'xrep', recentCommits: ['feat: bridge'], techStack: ['typescript'] }],
        claudeHighlights: ['Added passive GraphQL interceptor'],
        generatedAt: Date.now(),
      }),
    });

    const health = await testBridgeConnection('http://127.0.0.1:4789/', okFetch as unknown as typeof fetch);
    expect(health.ok).toBe(true);
    expect(health.message).toContain('2 repos');

    const ctx = await fetchBridgeContext('http://127.0.0.1:4789', 3, okFetch as unknown as typeof fetch);
    expect(ctx?.repos[0].name).toBe('xrep');

    const offlineFetch = vi.fn().mockRejectedValue(new Error('ECONNREFUSED'));
    const offlineHealth = await testBridgeConnection('http://127.0.0.1:4789', offlineFetch as unknown as typeof fetch);
    expect(offlineHealth.ok).toBe(false);
    expect(await fetchBridgeContext('', 3)).toBeNull();
    expect(await fetchBridgeContext('http://127.0.0.1:4789', 3, offlineFetch as unknown as typeof fetch)).toBeNull();

    const summary = composeContextSummary(
      {
        ...DEFAULT_CONFIG,
        userBio: 'Indie builder',
        productPosts: {
          ...DEFAULT_CONFIG.productPosts!,
          productsText: 'OfficeKit: macOS app',
          manualNotes: 'Fixed paste bug',
        },
      },
      ctx,
    );
    expect(summary.text).toContain('OfficeKit');
    expect(summary.text).toContain('xrep');
    expect(summary.sourceLabel).toContain('Git (1 repos)');

    const bioFallback = composeContextSummary({ ...DEFAULT_CONFIG, userBio: 'Only bio' }, null);
    expect(bioFallback.sourceLabel).toBe('Bio');
  });

  it('runs Hook Lab, expands hook to post queue, and runs all Studio agents', async () => {
    const store = setupStorage();
    await saveConfig({
      ...DEFAULT_CONFIG,
      anthropicApiKey: 'sk-ant-test',
      xHandle: '@sedhu_dev',
      productPosts: { ...DEFAULT_CONFIG.productPosts!, bridgeUrl: '' },
    });

    vi.stubGlobal(
      'fetch',
      vi.fn().mockImplementation(async () => ({
        ok: true,
        json: async () => ({
          content: [
            {
              type: 'text',
              text: JSON.stringify({
                summary: 'Top insight',
                items: [{ title: '@indie — hook', detail: 'Why it worked', url: 'https://x.com/i/status/1' }],
                title: 'Expanded Post Title',
                postText: 'Full X Premium post expanded from hook.',
              }),
            },
          ],
        }),
      })),
    );

    const hookRes = await runHookLab('GraphQL MV3', 'breakdown', false);
    expect(hookRes.ok).toBe(true);

    const expandRes = await expandHookToPost('Most extensions break on DOM.', 'breakdown', 'MV3');
    expect(expandRes.ok).toBe(true);
    expect((store['xrep_post_queue'] as Array<unknown>).length).toBe(1);

    const sampleTweets = [
      {
        tweetId: '1',
        authorHandle: 'alice',
        authorName: 'Alice',
        text: 'Shipping our AI developer tool today!',
        timestampIso: new Date().toISOString(),
        likeCount: 50,
        replyCount: 8,
        isPromoted: false,
        isReply: false,
        url: 'https://x.com/alice/status/1',
        authorFollowers: 1200,
      },
    ];

    for (const agentId of ['researcher', 'post_mortem', 'news_radar', 'analytics_coach', 'hook_lab'] as const) {
      const r = await runStudioAgentWithCandidates(agentId, async () => sampleTweets);
      expect(r.ok).toBe(true);
    }
  });
});
