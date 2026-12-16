import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { DEFAULT_CONFIG, getConfig, saveConfig, setBridgeSyncForTests } from '../src/shared/storage';

// The Mac app owns settings. The extension reads them from GET /settings and writes them with
// PUT /settings. When the Mac app is not reachable it falls back to its local copy.

const realFetch = globalThis.fetch;
const realChrome = (globalThis as unknown as { chrome?: unknown }).chrome;

function setupChrome() {
  const store: Record<string, unknown> = {};
  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (key: string | string[]) => {
          const keys = Array.isArray(key) ? key : [key];
          const out: Record<string, unknown> = {};
          for (const k of keys) if (k in store) out[k] = store[k];
          return out;
        },
        set: async (obj: Record<string, unknown>) => {
          Object.assign(store, obj);
        },
      },
    },
  };
  return store;
}

function stubFetch(handler: (url: string, init?: RequestInit) => Response | Promise<Response>) {
  const calls: Array<{ url: string; init?: RequestInit }> = [];
  globalThis.fetch = (async (url: string | URL | Request, init?: RequestInit) => {
    const href = String(url);
    calls.push({ url: href, init });
    return handler(href, init);
  }) as typeof fetch;
  return calls;
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { 'content-type': 'application/json' } });

describe('settings live in the Mac app', () => {
  beforeEach(() => {
    setupChrome();
    setBridgeSyncForTests(true);
  });

  afterEach(() => {
    globalThis.fetch = realFetch;
    (globalThis as unknown as { chrome?: unknown }).chrome = realChrome;
    setBridgeSyncForTests(false);
  });

  it('getConfig uses the settings the Mac app returns and reports which keys are saved, never the keys', async () => {
    stubFetch(() => json({ ok: true }));
    await saveConfig({ ...DEFAULT_CONFIG, userBio: 'local bio' });
    stubFetch((url) => {
      if (url.endsWith('/settings')) {
        return json({ claudeModel: 'claude-sonnet-4-5', keysSaved: { anthropicApiKey: true, typesafeApiKey: false } });
      }
      return json({}, 404);
    });
    const cfg = await getConfig();
    expect(cfg.claudeModel).toBe('claude-sonnet-4-5');
    expect(cfg.anthropicKeySaved).toBe(true);
    expect(cfg.typesafeKeySaved).toBe(false);
    expect(cfg.anthropicApiKey).toBe('');
    expect(cfg.userBio).toBe(DEFAULT_CONFIG.userBio);
  });

  it('fills fields the Mac app does not have with defaults', async () => {
    stubFetch(() => json({ claudeModel: 'claude-haiku-4-5' }));
    await saveConfig({ ...DEFAULT_CONFIG });
    const cfg = await getConfig();
    expect(cfg.engagement.followBackEnabled).toBe(DEFAULT_CONFIG.engagement.followBackEnabled);
    expect(cfg.analyticsEnabled).toBe(false);
  });

  it('falls back to the local copy when the Mac app is not reachable, and then no key is known to be saved', async () => {
    stubFetch(() => {
      throw new TypeError('Failed to fetch');
    });
    await saveConfig({ ...DEFAULT_CONFIG, userBio: 'local bio', anthropicKeySaved: true });
    const cfg = await getConfig();
    expect(cfg.userBio).toBe('local bio');
    expect(cfg.anthropicKeySaved).toBe(false);
  });

  it('falls back to the local copy when the Mac app returns no settings yet', async () => {
    stubFetch(() => json({}));
    await saveConfig({ ...DEFAULT_CONFIG, userBio: 'local bio' });
    const cfg = await getConfig();
    expect(cfg.userBio).toBe('local bio');
  });

  it('saveConfig writes the whole config to PUT /settings', async () => {
    const sent = stubFetch(() => json({ ok: true }));
    await saveConfig({ ...DEFAULT_CONFIG, anthropicApiKey: 'sk-ant-saved' });
    const put = sent.find((c) => c.url.endsWith('/settings') && c.init?.method === 'PUT');
    expect(put).toBeDefined();
    expect(JSON.parse(String(put?.init?.body))).toMatchObject({ anthropicApiKey: 'sk-ant-saved' });
  });

  it('does not contact the Mac app at all when sync is off (tests and offline builds)', async () => {
    setBridgeSyncForTests(false);
    const calls = stubFetch(() => json({ claudeModel: 'claude-sonnet-4-5' }));
    await saveConfig({ ...DEFAULT_CONFIG, userBio: 'local bio', anthropicKeySaved: true });
    const cfg = await getConfig();
    expect(calls).toHaveLength(0);
    expect(cfg.userBio).toBe('local bio');
    expect(cfg.anthropicKeySaved).toBe(true);
  });
});
