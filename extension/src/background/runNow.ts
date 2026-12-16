import { ensureTodayStats, getConfig } from '../shared/storage';
import { bridgeUrlFor } from '../shared/bridge';
import { fetchReplyBudget } from './replyDrafter';
import {
  runCycle,
  runDailyPost,
  runFollowBackCycle,
  runHandshakeCycle,
  runMentionsCycle,
} from './orchestrator';

/** The tracks the popup can run on demand, one button per card. */
export type RunNowTrack = 'replies' | 'handshake' | 'checkin' | 'mentions' | 'followBack';

type Result = { ok: boolean; message: string };

export interface RunNowDeps {
  /** The Mac app's platform-warning pause, or null when the Mac app is not reachable. */
  macPause: () => Promise<{ paused: boolean; pauseMessage: string } | null>;
  now: () => number;
  run: Record<RunNowTrack, () => Promise<Result>>;
}

async function runReplies(): Promise<Result> {
  await runCycle('manual');
  const stats = await ensureTodayStats(await getConfig());
  return { ok: !String(stats.status).startsWith('paused'), message: stats.statusMessage || 'Run finished.' };
}

const defaultDeps: RunNowDeps = {
  macPause: async () => fetchReplyBudget(bridgeUrlFor(await getConfig())),
  now: () => Date.now(),
  run: {
    replies: runReplies,
    handshake: () => runHandshakeCycle('manual'),
    checkin: () => runDailyPost('manual'),
    mentions: () => runMentionsCycle('manual'),
    followBack: () => runFollowBackCycle('manual'),
  },
};

/**
 * Runs one track now, because the owner clicked its button. A manual run works even when the track
 * or Automation is switched off, and each track still applies its daily cap and the Mode (Dry Run
 * posts nothing). It never runs during a rate-limit cooldown or the Mac app's warning pause.
 */
export async function runTrackNow(track: RunNowTrack, deps: RunNowDeps = defaultDeps): Promise<Result> {
  const stats = await ensureTodayStats(await getConfig());
  if (stats.cooldownUntil && stats.cooldownUntil > deps.now()) {
    const until = new Date(stats.cooldownUntil).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
    return { ok: false, message: `Paused after a rate limit until ${until}.` };
  }
  const mac = await deps.macPause().catch(() => null);
  if (mac?.paused) return { ok: false, message: mac.pauseMessage || 'Paused by XRep Studio after a platform warning.' };
  return deps.run[track]();
}
