import { beforeEach, describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { FOLLOWER_SYNC_ALARM_NAME, runFollowerSyncCycle, scheduleFollowerSync } from '../src/background/orchestrator';
import { DEFAULT_CONFIG, getConfig, saveConfig } from '../src/shared/storage';
import type { ExtensionConfig } from '../src/shared/types';

// Analytics (follower counts, follower lists, passive GraphQL watch) is off by default.
// These tests pin that: the follower sync must not schedule, run or touch a tab while it is off.

function setupChrome() {
  const store: Record<string, unknown> = {};
  const alarms: Record<string, unknown> = {};
  const tabsCreated: unknown[] = [];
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
    alarms: {
      create: async (name: string, info: unknown) => {
        alarms[name] = info;
      },
      clear: async (name: string) => {
        delete alarms[name];
        return true;
      },
      get: async () => undefined,
    },
    runtime: {
      getPlatformInfo: (cb: (info: unknown) => void) => cb({}),
      onMessage: { addListener: () => undefined },
      onInstalled: { addListener: () => undefined },
    },
    tabs: {
      create: async (opts: unknown) => {
        tabsCreated.push(opts);
        return { id: 1 };
      },
      update: async () => ({ id: 1 }),
      query: async () => [],
    },
  };
  return { store, alarms, tabsCreated };
}

function followerSyncConfig(overrides: Partial<ExtensionConfig> = {}): ExtensionConfig {
  return {
    ...DEFAULT_CONFIG,
    xHandle: 'someone',
    engagement: { ...DEFAULT_CONFIG.engagement, followerSyncEnabled: true },
    ...overrides,
  };
}

describe('analytics gate (off by default)', () => {
  beforeEach(() => {
    setupChrome();
  });

  it('defaults analyticsEnabled to false', () => {
    expect(DEFAULT_CONFIG.analyticsEnabled).toBe(false);
  });

  it('does not schedule a follower sync alarm while analytics is off', async () => {
    const { alarms } = setupChrome();
    const cfg = followerSyncConfig({ analyticsEnabled: false });
    await scheduleFollowerSync(cfg);
    expect(alarms[FOLLOWER_SYNC_ALARM_NAME]).toBeUndefined();
  });

  it('does not run a follower sync or open a tab while analytics is off', async () => {
    const { tabsCreated } = setupChrome();
    await saveConfig(followerSyncConfig({ analyticsEnabled: false }));
    const res = await runFollowerSyncCycle('manual');
    expect(res.ok).toBe(true);
    expect(res.message).toContain('Analytics off');
    expect(tabsCreated).toHaveLength(0);
  });

  it('stored config without the key still reads as analytics off', async () => {
    setupChrome();
    await saveConfig({ ...DEFAULT_CONFIG, analyticsEnabled: undefined } as unknown as ExtensionConfig);
    const cfg = await getConfig();
    expect(cfg.analyticsEnabled).toBe(false);
  });
});

describe('manifest does not inject the passive GraphQL watcher', () => {
  it('has no content script that patches X network calls', () => {
    const manifest = JSON.parse(
      readFileSync(join(__dirname, '..', 'public', 'manifest.json'), 'utf8'),
    ) as { content_scripts: Array<{ js: string[]; world?: string }> };
    const jsFiles = manifest.content_scripts.flatMap((c) => c.js);
    expect(jsFiles).not.toContain('interceptor.js');
    expect(manifest.content_scripts.some((c) => c.world === 'MAIN')).toBe(false);
  });
});
