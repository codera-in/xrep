import { beforeAll, describe, expect, it } from 'vitest';
import { pollDesktopBridge, DESKTOP_BRIDGE_URL } from '../src/background/desktopBridge';

// End to end: the worker's real poll code talks to a running XRepMac app over real HTTP.
// Run the app first, then: XREP_E2E=1 npx vitest run tests/e2e-controller.test.ts
const enabled = process.env.XREP_E2E === '1';

describe.skipIf(!enabled)('worker to Mac controller, real HTTP', () => {
  beforeAll(() => {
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
      // X answers the publish with a rate limit.
      tabs: {
        query: async () => [{ id: 7, status: 'complete' }],
        create: async () => ({ id: 7 }),
        update: async () => ({ id: 7 }),
        get: async () => ({ id: 7, status: 'complete', url: 'https://x.com/home' }),
        sendMessage: async () => ({ ok: false, reason: 'rate_limited', message: 'Rate limit hit' }),
      },
    };
  });

  it('dispatches the queued job, reports the strike, and the controller pauses', { timeout: 60000 }, async () => {
    const before = (await (await fetch(`${DESKTOP_BRIDGE_URL}/health`)).json()) as { paused: boolean };
    expect(before.paused).toBe(false);

    // The seeded job is picked up over HTTP, run, and its rate limit reported back.
    const status = await pollDesktopBridge();
    expect(status.connected).toBe(true);

    const after = (await (await fetch(`${DESKTOP_BRIDGE_URL}/health`)).json()) as {
      paused: boolean;
      pauseMessage: string;
    };
    expect(after.paused).toBe(true);
    expect(after.pauseMessage).toContain('strike 1');

    // While paused, the controller hands out no jobs.
    const pending = (await (await fetch(`${DESKTOP_BRIDGE_URL}/jobs/pending`)).json()) as { jobs: unknown[] };
    expect(pending.jobs).toEqual([]);
  });
});
