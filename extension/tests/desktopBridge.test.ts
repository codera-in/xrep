import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import { pollDesktopBridge } from '../src/background/desktopBridge';

type Call = { url: string; body?: unknown };

function installChrome(rateLimited: { ok: false; reason: string; message: string } | { ok: true }) {
  const store: Record<string, unknown> = {};
  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (k: string | string[]) => {
          const keys = typeof k === 'string' ? [k] : k;
          return Object.fromEntries(keys.filter((key) => key in store).map((key) => [key, store[key]]));
        },
        set: async (items: Record<string, unknown>) => Object.assign(store, items),
      },
    },
    tabs: {
      query: async () => [{ id: 7, status: 'complete' }],
      create: async () => ({ id: 7 }),
      update: async () => ({ id: 7 }),
      get: async () => ({ id: 7, status: 'complete' }),
      sendMessage: async () => rateLimited,
    },
  };
  return store;
}

function fakeMac(job: Record<string, unknown>) {
  const calls: Call[] = [];
  const fetchFn = (async (url: string, init?: RequestInit) => {
    const body = init?.body ? JSON.parse(String(init.body)) : undefined;
    calls.push({ url, body });
    if (url.endsWith('/jobs/pending')) {
      return { ok: true, status: 200, json: async () => ({ jobs: [job] }) } as Response;
    }
    return { ok: true, status: 200, json: async () => ({ ok: true }) } as Response;
  }) as unknown as typeof fetch;
  return { calls, fetchFn };
}

describe('desktop bridge worker reports warnings to the Mac controller', () => {
  beforeEach(() => {
    installChrome({ ok: false, reason: 'rate_limited', message: 'Rate limit hit' });
  });
  afterEach(() => {
    delete (globalThis as unknown as { chrome?: unknown }).chrome;
  });

  it('sends rate_limited with the result so the controller can count a strike', { timeout: 30000 }, async () => {
    const job = {
      id: 'job-1',
      createdAt: new Date().toISOString(),
      accountId: 'acc',
      accountLabel: 'Test',
      platform: 'x',
      action: 'PUBLISH_POST',
      text: 'hello',
      dryRun: false,
      status: 'dispatched',
    };
    const { calls, fetchFn } = fakeMac(job);
    await pollDesktopBridge(fetchFn);
    const result = calls.find((c) => c.url.endsWith('/jobs/job-1/result'));
    expect(result).toBeDefined();
    expect(result?.body).toMatchObject({ ok: false, message: 'Rate limit hit', reason: 'rate_limited' });
  });

  it('sends no reason for a success', { timeout: 30000 }, async () => {
    (globalThis as unknown as { chrome: { tabs: { sendMessage: unknown } } }).chrome.tabs.sendMessage = async () => ({ ok: true });
    const job = {
      id: 'job-2',
      createdAt: new Date().toISOString(),
      accountId: 'acc',
      accountLabel: 'Test',
      platform: 'x',
      action: 'PUBLISH_POST',
      text: 'hello',
      dryRun: true,
      status: 'dispatched',
    };
    const { calls, fetchFn } = fakeMac(job);
    await pollDesktopBridge(fetchFn);
    const result = calls.find((c) => c.url.endsWith('/jobs/job-2/result'));
    expect(result?.body).toMatchObject({ ok: true });
    expect((result?.body as { reason?: string }).reason).toBeUndefined();
  });
});
