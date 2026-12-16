import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { runTrackNow, type RunNowDeps, type RunNowTrack } from '../src/background/runNow';
import { DEFAULT_CONFIG, ensureTodayStats, saveStats } from '../src/shared/storage';

function setupChrome() {
  const store: Record<string, unknown> = { xrep_config: { ...DEFAULT_CONFIG } };
  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (k: string | string[]) => {
          const keys = Array.isArray(k) ? k : [k];
          return Object.fromEntries(keys.filter((x) => x in store).map((x) => [x, store[x]]));
        },
        set: async (o: Record<string, unknown>) => Object.assign(store, o),
      },
    },
  };
}

function deps(overrides: Partial<RunNowDeps> = {}) {
  const ran: RunNowTrack[] = [];
  const run = Object.fromEntries(
    (['replies', 'handshake', 'checkin', 'mentions', 'followBack'] as RunNowTrack[]).map((t) => [
      t,
      async () => {
        ran.push(t);
        return { ok: true, message: `${t} done` };
      },
    ]),
  ) as RunNowDeps['run'];
  return { ran, deps: { macPause: async () => ({ paused: false, pauseMessage: '' }), now: () => Date.now(), run, ...overrides } };
}

describe('Run now on a track card', () => {
  beforeEach(setupChrome);
  afterEach(() => vi.unstubAllGlobals());

  it('runs only the track whose button was clicked and returns its result', async () => {
    const { ran, deps: d } = deps();
    const res = await runTrackNow('mentions', d);
    expect(ran).toEqual(['mentions']);
    expect(res).toEqual({ ok: true, message: 'mentions done' });
  });

  it('runs even when the track and Automation are off: the click is the owner asking', async () => {
    const { ran, deps: d } = deps();
    expect(DEFAULT_CONFIG.handshake.enabled).toBe(false);
    await runTrackNow('handshake', d);
    expect(ran).toEqual(['handshake']);
  });

  it('refuses during a rate-limit cooldown', async () => {
    const stats = await ensureTodayStats({ ...DEFAULT_CONFIG });
    stats.cooldownUntil = Date.now() + 3600_000;
    await saveStats(stats);
    const { ran, deps: d } = deps();
    const res = await runTrackNow('replies', d);
    expect(res.ok).toBe(false);
    expect(res.message).toMatch(/Paused after a rate limit until/);
    expect(ran).toEqual([]);
  });

  it("refuses while XRep Studio's platform-warning pause is on", async () => {
    const { ran, deps: d } = deps({ macPause: async () => ({ paused: true, pauseMessage: 'Paused until Wed 10:00.' }) });
    const res = await runTrackNow('checkin', d);
    expect(res).toEqual({ ok: false, message: 'Paused until Wed 10:00.' });
    expect(ran).toEqual([]);
  });

  it('still runs when XRep Studio is not reachable (no pause known)', async () => {
    const { ran, deps: d } = deps({ macPause: async () => null });
    await runTrackNow('followBack', d);
    expect(ran).toEqual(['followBack']);
  });
});
