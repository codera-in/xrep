import { afterEach, describe, expect, it, vi } from 'vitest';
import { DEFAULT_CONFIG, setBridgeSyncForTests, updateConfig } from '../src/shared/storage';

// A fake Mac app holding the settings document, and chrome.storage for the local copy.
function setup(macSettings: Record<string, unknown> | null) {
  let doc = macSettings;
  const local: Record<string, unknown> = {
    xrep_config: { ...DEFAULT_CONFIG, enabled: true }, // stale local copy: every track off
  };
  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (k: string) => ({ [k]: local[k] }),
        set: async (o: Record<string, unknown>) => Object.assign(local, o),
      },
    },
  };
  vi.stubGlobal('fetch', async (_url: string, init?: { method?: string; body?: string }) => {
    if (doc === null) throw new Error('Mac app not running');
    if (init?.method === 'PUT') {
      doc = JSON.parse(init.body ?? '{}');
      return new Response('{"ok":true}');
    }
    return new Response(JSON.stringify(doc));
  });
  setBridgeSyncForTests(true);
  return { mac: () => doc };
}

afterEach(() => {
  setBridgeSyncForTests(false);
  vi.unstubAllGlobals();
});

const tracksOn = {
  ...DEFAULT_CONFIG,
  enabled: true,
  handshake: { ...DEFAULT_CONFIG.handshake, enabled: true },
  dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true },
  engagement: { ...DEFAULT_CONFIG.engagement, replyToMentionsEnabled: true, followBackEnabled: true },
  productPosts: { ...DEFAULT_CONFIG.productPosts!, enabled: true },
};

describe('the extension changes only the settings it means to', () => {
  it("switching Automation off keeps the tracks the owner turned on in the Mac app", async () => {
    const { mac } = setup(JSON.parse(JSON.stringify(tracksOn)));
    await updateConfig((c) => {
      c.enabled = false;
    });
    const saved = mac() as typeof tracksOn;
    expect(saved.enabled).toBe(false);
    expect(saved.handshake.enabled).toBe(true);
    expect(saved.dailyPost.enabled).toBe(true);
    expect(saved.engagement.replyToMentionsEnabled).toBe(true);
    expect(saved.engagement.followBackEnabled).toBe(true);
    expect(saved.productPosts.enabled).toBe(true);
  });

  it('never pushes the local copy over the Mac app when the Mac app is unreachable', async () => {
    const { mac } = setup(null);
    const result = await updateConfig((c) => {
      c.enabled = false;
    });
    expect(result.enabled).toBe(false);
    expect(mac()).toBeNull();
  });
});
