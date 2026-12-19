import {
  addToPostQueue,
  addToQueue,
  appendLog,
  appendTriggerLog,
  ensureTodayStats,
  getActiveCooldownHandles,
  getCachedFollowerCount,
  getConfig,
  getFollowerTrackerState,
  getLocalDateString,
  getRecentPostTitles,
  getRepliedTweetIds,
  recordPublishedPostTitle,
  recordRepliedTweet,
  removeFromPostQueue,
  removeFromQueue,
  updateConfig,
  saveFollowerTrackerState,
  saveStats,
  setCachedFollowerCount,
} from '../shared/storage';
import type {
  ContentMessage,
  DailyStats,
  ExtensionConfig,
  FollowBackResult,
  FollowerCountResult,
  FollowerScanResult,
  PostFormat,
  PostResult,
  PostSlot,
  QueuedPost,
  ScanResult,
  TrackName,
  TriggerLogEntry,
  TweetCandidate,
} from '../shared/types';
import {
  POST_FORMAT_META,
  generateDailyPostVariation,
  generateMentionReply,
  generateProductPost,
  generateReply,
} from './claudeClient';
import { composeContextSummary, fetchBridgeContext } from './studio';
import { evaluatePostWithJev, type PostIntent } from './jevClient';
import { bridgeUrlFor } from '../shared/bridge';
import { sendDebugLog } from './debugLog';
import {
  computeNextDelayMinutes,
  isWithinActiveHours,
  msUntilNextActiveWindow,
  pickRandomTarget,
} from './scheduler';

export const ALARM_NAME = 'xrep_next_run';
export const DAILY_POST_ALARM_NAME = 'xrep_daily_post';
export const HANDSHAKE_ALARM_NAME = 'xrep_handshake';
export const MENTIONS_ALARM_NAME = 'xrep_mentions';
export const FOLLOW_BACK_ALARM_NAME = 'xrep_follow_back';
export const FOLLOWER_SYNC_ALARM_NAME = 'xrep_follower_sync';

/** Follower counts and follower-list scans run only when the owner turns analytics on. */
export function analyticsAllowed(cfg: { analyticsEnabled?: boolean }): boolean {
  return cfg.analyticsEnabled === true;
}
export const PRODUCT_POST_ALARM_NAME = 'xrep_product_post';
export const MIN_GAP_BETWEEN_TRACKS_MS = 3 * 60_000;

let isRunningCycle = false;

function isTrackBlockedBySpacingOrCooldown(stats: DailyStats, nowMs = Date.now()): boolean {
  if (stats.cooldownUntil && nowMs < stats.cooldownUntil) return true;
  if (stats.lastAnyActionAt && nowMs - stats.lastAnyActionAt < MIN_GAP_BETWEEN_TRACKS_MS) return true;
  return false;
}

async function recordTrigger(
  stats: DailyStats,
  track: TrackName,
  trigger: 'alarm' | 'manual',
  outcome: TriggerLogEntry['outcome'],
  candidatesScanned = 0,
  skippedCount = 0,
  sentCount = 0,
  reason?: string,
): Promise<void> {
  stats.triggerCounts = stats.triggerCounts ?? {};
  stats.triggerCounts[track] = (stats.triggerCounts[track] ?? 0) + 1;
  await saveStats(stats);
  await appendTriggerLog({
    id: crypto.randomUUID(),
    timestamp: Date.now(),
    track,
    trigger,
    candidatesScanned,
    skippedCount,
    sentCount,
    outcome,
    reason,
  });
  // Every run's outcome also goes to the Mac app's log, so a track that stops acting can be
  // diagnosed from the Mac (skips and deferrals were invisible there before).
  const level = outcome === 'failed' ? 'WARN' : 'INFO';
  await sendDebugLog(level, `track:${track}`, `${trigger} ${outcome}${reason ? `: ${reason}` : ''} (scanned ${candidatesScanned}, skipped ${skippedCount}, sent ${sentCount})`);
}

async function deferAlarmShort(alarmName: string, stats: DailyStats, field: 'nextRunAt' | 'nextHandshakeAt' | 'nextMentionAt' | 'nextFollowBackAt'): Promise<void> {
  const baseMs = stats.cooldownUntil && Date.now() < stats.cooldownUntil
    ? stats.cooldownUntil - Date.now() + 60_000
    : (3.5 + Math.random() * 2.5) * 60_000;
  const when = Date.now() + baseMs;
  stats[field] = when;
  await saveStats(stats);
  await chrome.alarms.clear(alarmName);
  await chrome.alarms.create(alarmName, { when });
}

export function isCycleRunning(): boolean {
  return isRunningCycle;
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitForTabComplete(tabId: number, timeoutMs = 15000): Promise<void> {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const tab = await chrome.tabs.get(tabId);
    if (tab.status === 'complete') return;
    await sleep(400);
  }
  // X notifications/streaming tabs can keep tab.status as 'loading' even after DOM is interactive;
  // proceed and let the content script's DOM polling handle readiness.
}

export function isXUrl(url: string | undefined): boolean {
  if (!url) return false;
  try {
    const host = new URL(url).hostname.toLowerCase();
    return host === 'x.com' || host.endsWith('.x.com') || host === 'twitter.com' || host.endsWith('.twitter.com');
  } catch {
    return false;
  }
}

/** The page script only runs on X and LinkedIn; never send page commands to any other site. */
export function isSupportedSiteUrl(url: string | undefined): boolean {
  if (isXUrl(url)) return true;
  try {
    return url ? new URL(url).hostname.toLowerCase().endsWith('linkedin.com') : false;
  } catch {
    return false;
  }
}

/** The tab the running automation is driving, so the drafter in that tab can stay out of the way. */
let automationTabId: number | null = null;

/** True while a cycle is running and driving this tab. */
export function isAutomationTab(tabId: number | undefined): boolean {
  return isRunningCycle && tabId !== undefined && tabId === automationTabId;
}

/** How long XRep waits for its tab to accept leaving before moving it anyway. */
const ALLOW_LEAVE_WAIT_MS = 1000;

/**
 * Moves XRep's own tab to `url`. The page is first told that leaving is fine, so a composer XRep
 * left text in does not pop X's "Leave site?" dialog, which brings Chrome to the front and stalls
 * the run. Only for XRep's tab: never call it on a tab of the owner's.
 */
export async function navigateAutomationTab(tabId: number, url: string): Promise<void> {
  // With background-tab reuse off, XRep drives a tab in the owner's window: X's warning stays there.
  const [tab, stats] = await Promise.all([
    chrome.tabs.get(tabId).catch(() => undefined),
    getConfig().then((c) => ensureTodayStats(c)).catch(() => undefined),
  ]);
  const ours = stats?.managedTabId === tabId || (stats?.managedWindowId !== undefined && tab?.windowId === stats.managedWindowId);
  if (!ours) {
    await chrome.tabs.update(tabId, { url });
    return;
  }
  await Promise.race([
    chrome.tabs.sendMessage(tabId, { type: 'ALLOW_LEAVE' } satisfies ContentMessage).catch(() => undefined),
    sleep(ALLOW_LEAVE_WAIT_MS),
  ]);
  await chrome.tabs.update(tabId, { url });
}

async function getOrCreateXTab(config: ExtensionConfig, stats: DailyStats, url: string): Promise<number> {
  automationTabId = await openXTab(config, stats, url);
  return automationTabId;
}

async function openXTab(config: ExtensionConfig, stats: DailyStats, url: string): Promise<number> {
  if (config.reuseBackgroundTab && stats.managedTabId) {
    try {
      const existing = await chrome.tabs.get(stats.managedTabId);
      // Reuse XRep's tab only while it is still on X. If the owner has taken it to another site,
      // leave it alone and open a fresh X tab instead of navigating their page away.
      // It must also still be in XRep's own window; a tab the owner dragged into theirs is theirs now.
      const inOwnWindow = !chrome.windows || existing.windowId === stats.managedWindowId;
      if (existing.id && isXUrl(existing.url ?? existing.pendingUrl) && inOwnWindow) {
        await navigateAutomationTab(existing.id, url);
        return existing.id;
      }
    } catch {
      // Tab was closed; fall through to create a new one
    }
  }

  if (config.reuseBackgroundTab && chrome.windows?.create) {
    // A separate window, opened behind the owner's without focus. XRep's tab is the active tab there,
    // so X draws the page fully (it leaves out the reply box in hidden tabs), and the owner's own
    // window and tabs are never switched.
    const win = await chrome.windows.create({ url, focused: false, state: 'normal', width: 1100, height: 900 });
    const tabId = win?.tabs?.[0]?.id;
    if (win?.id !== undefined && tabId !== undefined) {
      stats.managedTabId = tabId;
      stats.managedWindowId = win.id;
      await saveStats(stats);
      return tabId;
    }
  }

  if (!config.reuseBackgroundTab) {
    const tabs = await chrome.tabs.query({ url: 'https://x.com/*' });
    if (tabs.length > 0 && tabs[0].id) {
      await chrome.tabs.update(tabs[0].id, { url });
      return tabs[0].id;
    }
    throw new Error('No open x.com tab found. Open x.com or enable background tab reuse.');
  }

  const created = await chrome.tabs.create({ url, active: false });
  if (!created.id) {
    throw new Error('Failed to create background x.com tab.');
  }
  stats.managedTabId = created.id;
  await saveStats(stats);
  return created.id;
}

/**
 * Sends one message to the X/LinkedIn tab and waits for the reply.
 * Chrome slows timers in background tabs, so the page's short pauses can stretch past the timeout.
 * The tab is brought forward for the call, and the tab that was active before is restored afterwards.
 */
/** Chrome's wording when the page reloaded, navigated away or closed while XRep waited on it. */
const PAGE_GONE = /message channel closed|receiving end does not exist|message port closed/i;

/** Puts Chrome's "message channel closed…" into plain words; other errors pass through unchanged. */
export function explainTabError(err: unknown, label: string): Error {
  const text = err instanceof Error ? err.message : String(err);
  if (!PAGE_GONE.test(text)) return err instanceof Error ? err : new Error(text);
  return new Error(`The X page reloaded or moved away during ${label}, so this step was skipped. XRep tries again on the next run.`);
}

function withTimeout<T>(work: Promise<T>, label: string, timeoutMs: number): Promise<T> {
  return Promise.race([
    work.catch((err) => {
      throw explainTabError(err, label);
    }),
    new Promise<T>((_, reject) => setTimeout(() => reject(new Error(`Content script timed out on ${label}`)), timeoutMs)),
  ]);
}

async function pageIsHidden(tabId: number): Promise<boolean> {
  try {
    const reply = (await chrome.tabs.sendMessage(tabId, { type: 'PAGE_VISIBILITY' } satisfies ContentMessage)) as
      | { visibility?: string }
      | undefined;
    return reply?.visibility === 'hidden';
  } catch {
    return false;
  }
}

/**
 * X leaves out the reply box, and Chrome slows the page's timers, while a page is hidden.
 * XRep's own window is hidden when it is minimized or fully covered by other windows.
 * A minimized window is restored behind the owner's (no focus). XRep never brings its window
 * to the front: that switched the owner's active window mid-work, several times a run (Dec 17 2026).
 * A covered window stays as it is; Chrome started with --disable-backgrounding-occluded-windows
 * keeps drawing it, and without that flag the step fails and is logged with "page hidden".
 */
export async function showXRepWindowIfHidden(tabId: number, windowId: number): Promise<() => Promise<void>> {
  const nothing = async () => {};
  if (!chrome.windows?.update || !(await pageIsHidden(tabId))) return nothing;

  const win = await chrome.windows.get(windowId).catch(() => undefined);
  if (win?.state === 'minimized') {
    await chrome.windows.update(windowId, { state: 'normal', focused: false }).catch(() => {});
    await sleep(WINDOW_SETTLE_MS);
  }
  return nothing;
}

/** How long Chrome takes to draw a window it just showed. */
const WINDOW_SETTLE_MS = 600;

async function sendToTab<T>(tabId: number, message: ContentMessage, timeoutMs = 90000): Promise<T> {
  const tab = await chrome.tabs.get(tabId).catch(() => undefined);
  if (!tab || !isSupportedSiteUrl(tab.url ?? tab.pendingUrl)) {
    throw new Error(`XRep's tab is not on X or LinkedIn (${tab?.url ? new URL(tab.url).hostname : 'closed'}); skipped.`);
  }
  // In XRep's own window its tab is already the visible one; nothing of the owner's is touched.
  const stats = await ensureTodayStats(await getConfig()).catch(() => undefined);
  if (stats?.managedWindowId !== undefined && tab.windowId === stats.managedWindowId) {
    const giveBack = await showXRepWindowIfHidden(tabId, stats.managedWindowId);
    try {
      return await withTimeout(chrome.tabs.sendMessage(tabId, message) as Promise<T>, message.type, timeoutMs);
    } finally {
      await giveBack();
    }
  }
  // A tab in the owner's window (background tab reuse off): show it for the step, then switch back.
  const [previous] = await chrome.tabs.query({ active: true, currentWindow: true }).catch(() => []);
  const wasActive = previous?.id === tabId;
  await chrome.tabs.update(tabId, { active: true }).catch(() => {});
  try {
    return await withTimeout(chrome.tabs.sendMessage(tabId, message) as Promise<T>, message.type, timeoutMs);
  } finally {
    if (!wasActive && previous?.id) {
      await chrome.tabs.update(previous.id, { active: true }).catch(() => {});
    }
  }
}

/**
 * Replies under the post; when X has not drawn the reply box there (a covered or background window),
 * replies once from X's compose page, set up as a reply to this post and prefilled. Auto-replies and
 * Handshake both use it; Handshake lacked the second try and failed every run while covered (Dec 17 2026).
 */
async function postReplyWithFallback(
  tabId: number,
  stats: DailyStats,
  config: ExtensionConfig,
  chosen: Pick<TweetCandidate, 'tweetId' | 'authorHandle'>,
  replyText: string,
  dryRun: boolean,
): Promise<PostResult> {
  const postRes = await sendToTab<PostResult>(tabId, {
    type: 'POST_REPLY',
    tweetId: chosen.tweetId,
    replyText,
    typingSpeed: config.typingSpeed,
    dryRun,
  });
  if (postRes.ok || !postRes.message.startsWith('Reply composer did not open')) return postRes;

  await setRunStep(stats, 94, `Replying to @${chosen.authorHandle} from X's compose page...`);
  const intentUrl = `https://x.com/intent/post?in_reply_to=${encodeURIComponent(chosen.tweetId)}&text=${encodeURIComponent(replyText)}`;
  await navigateAutomationTab(tabId, intentUrl);
  await sleep(800);
  await waitForTabComplete(tabId);
  await sleep(2000);
  const second = await sendToTab<PostResult>(tabId, { type: 'POST_REPLY_COMPOSE_PAGE', replyText, dryRun });
  return second.ok ? second : { ...second, message: `${second.message} First try: ${postRes.message}` };
}

export async function scheduleNextRun(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));

  if (!cfg.enabled) {
    st.nextRunAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  let delayMs: number;

  if (st.repliesSent >= st.todayTarget) {
    // Done for today; schedule for tomorrow's active window
    const tomorrow = new Date(now);
    tomorrow.setDate(tomorrow.getDate() + 1);
    tomorrow.setHours(cfg.activeHoursStart, 5, 0, 0);
    delayMs = Math.max(60_000, tomorrow.getTime() - now.getTime());
  } else if (!isWithinActiveHours(now, cfg.activeHoursStart, cfg.activeHoursEnd)) {
    delayMs = msUntilNextActiveWindow(now, cfg.activeHoursStart);
  } else {
    const delayMinutes = computeNextDelayMinutes(cfg, st, now);
    delayMs = delayMinutes * 60_000;
  }

  const nextRunAt = Date.now() + delayMs;
  st.nextRunAt = nextRunAt;
  await saveStats(st);
  await chrome.alarms.create(ALARM_NAME, { when: nextRunAt });
}

function parseTimeToTodayMs(hhmm: string, baseDate: Date): number {
  const [hRaw, mRaw] = hhmm.split(':');
  const h = Math.max(0, Math.min(23, Number(hRaw) || 0));
  const m = Math.max(0, Math.min(59, Number(mRaw) || 0));
  const d = new Date(baseDate);
  d.setHours(h, m, 0, 0);
  return d.getTime();
}

export async function scheduleDailyPost(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(DAILY_POST_ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));

  // Through Zernio, XRep Studio posts the check-in; Chrome must not post it too.
  if (!cfg.dailyPost?.enabled || cfg.dailyPost.via === 'zernio') {
    st.nextDailyPostAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  const todayStr = getLocalDateString(now);
  const baseDay = new Date(now);
  if (st.lastDailyPostDate === todayStr) {
    baseDay.setDate(baseDay.getDate() + 1);
  }

  let startMs = parseTimeToTodayMs(cfg.dailyPost.windowStart, baseDay);
  let endMs = parseTimeToTodayMs(cfg.dailyPost.windowEnd, baseDay);
  if (endMs <= startMs) {
    endMs = startMs + 30 * 60_000;
  }

  // If today's window already passed and we haven't posted today, schedule for tomorrow
  if (now.getTime() > endMs) {
    baseDay.setDate(baseDay.getDate() + 1);
    startMs = parseTimeToTodayMs(cfg.dailyPost.windowStart, baseDay);
    endMs = parseTimeToTodayMs(cfg.dailyPost.windowEnd, baseDay);
    if (endMs <= startMs) endMs = startMs + 30 * 60_000;
  }

  const minTarget = Math.max(now.getTime() + 60_000, startMs);
  const when =
    minTarget >= endMs
      ? minTarget
      : minTarget + Math.floor(Math.random() * (endMs - minTarget));

  st.nextDailyPostAt = when;
  await saveStats(st);
  await chrome.alarms.create(DAILY_POST_ALARM_NAME, { when });
}

export async function scheduleHandshake(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(HANDSHAKE_ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));

  if (!cfg.handshake?.enabled) {
    st.nextHandshakeAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  let delayMs: number;
  if (st.handshakesSent >= cfg.handshake.dailyTarget) {
    const tomorrow = new Date(now);
    tomorrow.setDate(tomorrow.getDate() + 1);
    tomorrow.setHours(cfg.activeHoursStart, 10, 0, 0);
    delayMs = Math.max(60_000, tomorrow.getTime() - now.getTime());
  } else if (!isWithinActiveHours(now, cfg.activeHoursStart, cfg.activeHoursEnd)) {
    delayMs = msUntilNextActiveWindow(now, cfg.activeHoursStart);
  } else {
    const lo = Math.max(2, Math.min(cfg.handshake.minDelayMinutes, cfg.handshake.maxDelayMinutes));
    const hi = Math.max(lo, cfg.handshake.maxDelayMinutes);
    delayMs = (lo + Math.random() * (hi - lo)) * 60_000;
  }

  const when = Date.now() + delayMs;
  st.nextHandshakeAt = when;
  await saveStats(st);
  await chrome.alarms.create(HANDSHAKE_ALARM_NAME, { when });
}

export async function runHandshakeCycle(trigger: 'alarm' | 'manual'): Promise<{ ok: boolean; message: string }> {
  if (isRunningCycle) {
    if (trigger === 'alarm') await scheduleHandshake();
    return { ok: false, message: 'Another XRep task is currently running.' };
  }
  isRunningCycle = true;
  const keepAlive = setInterval(() => {
    chrome.runtime.getPlatformInfo(() => {});
  }, 15000);

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  let scheduledNext = false;

  try {
    if (trigger === 'alarm') {
      if (!config.handshake.enabled) return { ok: true, message: 'Handshake disabled.' };
      if (!isWithinActiveHours(new Date(), config.activeHoursStart, config.activeHoursEnd)) {
        await scheduleHandshake(config, stats);
        scheduledNext = true;
        return { ok: true, message: 'Outside active hours.' };
      }
      if (isTrackBlockedBySpacingOrCooldown(stats)) {
        await deferAlarmShort(HANDSHAKE_ALARM_NAME, stats, 'nextHandshakeAt');
        scheduledNext = true;
        await recordTrigger(stats, 'handshake', trigger, 'deferred', 0, 0, 0, 'Inter-track spacing / cooldown');
        return { ok: true, message: 'Deferred handshake for inter-track spacing / cooldown.' };
      }
      if (stats.handshakesSent >= config.handshake.dailyTarget) {
        await scheduleHandshake(config, stats);
        scheduledNext = true;
        return { ok: true, message: 'Daily handshake target reached.' };
      }
    }

    if (!config.anthropicKeySaved) {
      return { ok: false, message: 'Missing Anthropic API key.' };
    }

    const pool = config.handshake.queries.map((q) => q.trim()).filter(Boolean);
    const MAX_ATTEMPTS = 3;
    let tabId: number | undefined;
    let chosen: TweetCandidate | undefined;
    let replyText: string | null = null;
    let filterSummary = '';
    let lastSkipMessage = 'Handshake: no eligible connect posts found.';

    for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
      const rawQuery = pool.length > 0 ? pool[Math.floor(Math.random() * pool.length)] : '"let\'s connect" lang:en';
      const query = rawQuery.includes('lang:') ? rawQuery : `${rawQuery} lang:en`;
      const searchUrl = `https://x.com/search?q=${encodeURIComponent(query)}&src=typed_query&f=live`;

      await setRunStep(
        stats,
        18,
        attempt === 1 ? 'Handshake: searching connect posts...' : `Handshake: retrying another query (${attempt}/${MAX_ATTEMPTS})...`,
      );
      tabId = await getOrCreateXTab(config, stats, searchUrl);
      await sleep(800);
      await waitForTabComplete(tabId);
      await sleep(2200);

      const [excludeTweetIds, rawCooldownHandles] = await Promise.all([
        getRepliedTweetIds(),
        getActiveCooldownHandles(config.filters.authorCooldownHours),
      ]);
      const ownHandle = (config.xHandle ?? '').trim().replace(/^@/, '').toLowerCase();
      const cooldownHandles = ownHandle ? [...rawCooldownHandles, ownHandle] : rawCooldownHandles;

      await setRunStep(stats, 40, 'Handshake: scanning connect posts...');
      const scanRes = await sendToTab<ScanResult>(tabId, {
        type: 'SCAN_TWEETS',
        filters: config.filters,
        excludeTweetIds,
        cooldownHandles,
      });

      if (!scanRes.ok) {
        if (scanRes.reason === 'challenge' || scanRes.reason === 'rate_limited' || scanRes.reason === 'logged_out') {
          await pauseForSafety(
            config,
            stats,
            scanRes.reason === 'challenge' ? 'paused_challenge' : scanRes.reason === 'rate_limited' ? 'paused_rate_limit' : 'paused_logged_out',
            scanRes.message,
          );
        }
        return { ok: false, message: scanRes.message };
      }

      if (scanRes.tweets.length === 0) {
        lastSkipMessage = 'Handshake: no eligible connect posts found.';
        continue;
      }

      const triedOnPage = new Set<string>();
      for (let candIdx = 0; candIdx < 3; candIdx++) {
        const picked = await pickCandidateMatchingFollowers(tabId, scanRes.tweets, config, stats, 'Handshake', triedOnPage);
        if (!picked) {
          if (candIdx === 0) lastSkipMessage = 'Handshake: no connect posts matched follower range.';
          break;
        }

        const candidate = picked.candidate;
        triedOnPage.add(candidate.tweetId);
        let summary = `Handshake · Followers: ${picked.followers !== null ? picked.followers.toLocaleString() : 'any'} · Likes: ${candidate.likeCount}`;

        if (config.typesafeKeySaved) {
          await setRunStep(stats, 62, `Handshake: evaluating @${candidate.authorHandle} with Jev...`);
          const jev = await evaluatePostWithJev(bridgeUrlFor(config), candidate, config.niches);
          summary = `${summary} · ${jev.summary}`;
          if (jev.intent === 'off_topic' || (jev.intent !== 'networking' && !jev.relevant) || jev.noul < 0.35 || jev.dataPost) {
            await recordRepliedTweet(candidate.tweetId, candidate.authorHandle);
            await appendLog({
              id: crypto.randomUUID(),
              timestamp: Date.now(),
              tweetId: candidate.tweetId,
              tweetUrl: candidate.url,
              authorHandle: candidate.authorHandle,
              tweetSnippet: candidate.text.slice(0, 120),
              replyText: '—',
              niche: 'Handshake',
              outcome: 'skipped',
              filterDetails: summary,
            });
            lastSkipMessage = `Handshake skipped @${candidate.authorHandle} (${jev.intent}).`;
            continue;
          }
        }

        await setRunStep(stats, 74, `Handshake: drafting connect reply to @${candidate.authorHandle}...`);
        const draft = await generateReply(config, candidate, fetch, 'networking', 2);
        if (!draft) {
          await recordRepliedTweet(candidate.tweetId, candidate.authorHandle);
          lastSkipMessage = `Handshake skipped @${candidate.authorHandle} (Haiku SKIP).`;
          continue;
        }

        chosen = candidate;
        replyText = draft;
        filterSummary = summary;
        break;
      }
      if (chosen) break;
    }

    if (!chosen || !replyText || !tabId) {
      stats.status = 'idle';
      stats.statusMessage = lastSkipMessage;
      await saveStats(stats);
      await recordTrigger(stats, 'handshake', trigger, 'skipped', 0, 1, 0, lastSkipMessage);
      if (config.handshake.enabled) {
        await scheduleHandshake(config, stats);
        scheduledNext = true;
      }
      return { ok: true, message: stats.statusMessage };
    }

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 85, `Handshake: opening @${chosen.authorHandle}'s post...`);
    await navigateAutomationTab(tabId, chosen.url);
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    await setRunStep(stats, 92, `Handshake: replying to @${chosen.authorHandle}...`);
    const postRes = await postReplyWithFallback(tabId, stats, config, chosen, replyText, isDryRun);

    if (!postRes.ok) {
      if (postRes.reason === 'challenge' || postRes.reason === 'rate_limited' || postRes.reason === 'logged_out') {
        await pauseForSafety(
          config,
          stats,
          postRes.reason === 'challenge' ? 'paused_challenge' : postRes.reason === 'rate_limited' ? 'paused_rate_limit' : 'paused_logged_out',
          postRes.message,
        );
        scheduledNext = true;
        return { ok: false, message: postRes.message };
      }
      // Record the failure and don't pick this post again: it failed the same way on every later
      // run and nothing showed it (same fix as auto-replies). This also starts the author's cooldown.
      await appendLog({
        id: crypto.randomUUID(),
        timestamp: Date.now(),
        tweetId: chosen.tweetId,
        tweetUrl: chosen.url,
        authorHandle: chosen.authorHandle,
        tweetSnippet: chosen.text.slice(0, 120),
        replyText,
        niche: 'Handshake',
        outcome: 'failed',
        filterDetails: filterSummary,
        error: postRes.message,
      });
      await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
      stats.status = 'error';
      stats.statusMessage = `Handshake to @${chosen.authorHandle} failed: ${postRes.message}`;
      await saveStats(stats);
      await recordTrigger(stats, 'handshake', trigger, 'failed', 1, 0, 0, postRes.message);
      return { ok: false, message: postRes.message };
    }

    let followedNote = '';
    const maxCombinedFollows = (config.engagement.maxFollowBacksPerDay ?? 12) + 10;
    if (config.handshake.followOnConnect && stats.followBacksSent < maxCombinedFollows) {
      const followRes = await sendToTab<PostResult>(tabId, {
        type: 'FOLLOW_ON_PAGE',
        handle: chosen.authorHandle,
        dryRun: isDryRun,
      });
      if (!followRes.ok && (followRes.reason === 'rate_limited' || followRes.reason === 'challenge')) {
        await pauseForSafety(
          config,
          stats,
          followRes.reason === 'challenge' ? 'paused_challenge' : 'paused_rate_limit',
          followRes.message,
        );
      } else if (followRes.ok) {
        followedNote = ' + Followed';
        if (!isDryRun) stats.followBacksSent += 1;
      }
    }

    await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
    const doneAt = Date.now();
    stats.lastHandshakeAt = doneAt;
    stats.lastAnyActionAt = doneAt;
    if (!isDryRun) {
      stats.handshakesSent += 1;
    }
    stats.status = 'idle';
    stats.statusMessage = `Handshake sent to @${chosen.authorHandle}${followedNote}`;
    await saveStats(stats);

    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: chosen.tweetId,
      tweetUrl: chosen.url,
      authorHandle: chosen.authorHandle,
      tweetSnippet: chosen.text.slice(0, 120),
      replyText,
      niche: 'Handshake',
      outcome: isDryRun ? 'dry_run' : 'sent',
      filterDetails: `${filterSummary}${followedNote}`,
    });

    await recordTrigger(stats, 'handshake', trigger, isDryRun ? 'dry_run' : 'sent', 1, 0, isDryRun ? 0 : 1);
    if (config.handshake.enabled) {
      await scheduleHandshake(config, stats);
      scheduledNext = true;
    }
    return { ok: true, message: stats.statusMessage };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    stats.status = 'error';
    stats.statusMessage = msg;
    await saveStats(stats);
    return { ok: false, message: msg };
  } finally {
    clearInterval(keepAlive);
    if (stats.status === 'running') stats.status = 'idle';
    stats.runProgress = undefined;
    stats.runStep = undefined;
    await saveStats(stats);
    if (!scheduledNext && config.handshake.enabled && (trigger === 'alarm' || (stats.nextHandshakeAt && stats.nextHandshakeAt <= Date.now()))) {
      await scheduleHandshake(config, stats);
    }
    isRunningCycle = false;
  }
}

function shouldPostCheckInToday(config: ExtensionConfig, stats: DailyStats, todayStr: string): boolean {
  if (config.dailyPost.frequency !== '4_5_per_week') return true;
  const recent = (stats.recentDailyPostDates ?? []).filter((d) => {
    const diffDays = (Date.parse(todayStr) - Date.parse(d)) / (24 * 3600 * 1000);
    return !Number.isNaN(diffDays) && diffDays > 0 && diffDays <= 6;
  });
  // Cap at 5 days per 7-day rolling window, and average ~4.5 days/week (~65% chance)
  if (recent.length >= 5) return false;
  if (recent.length <= 2) return true;
  return Math.random() < 0.65;
}

export async function runDailyPost(trigger: 'alarm' | 'manual'): Promise<{ ok: boolean; message: string }> {
  if (isRunningCycle) {
    return { ok: false, message: 'Another XRep task is currently running.' };
  }
  isRunningCycle = true;
  const keepAlive = setInterval(() => {
    chrome.runtime.getPlatformInfo(() => {});
  }, 15000);

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  const todayStr = getLocalDateString();

  try {
    if (config.dailyPost.via === 'zernio') {
      await scheduleDailyPost(config, stats);
      return { ok: true, message: 'The daily check-in is posted through Zernio by XRep Studio.' };
    }
    if (trigger === 'alarm') {
      if (!config.dailyPost.enabled || stats.lastDailyPostDate === todayStr) {
        await scheduleDailyPost(config, stats);
        return { ok: true, message: 'Already posted today or disabled.' };
      }
      if (!shouldPostCheckInToday(config, stats, todayStr)) {
        stats.lastDailyPostDate = todayStr; // Mark evaluated today so we don't re-roll today
        await saveStats(stats);
        await scheduleDailyPost(config, stats);
        return { ok: true, message: 'Skipped today to keep 4–5 days/week cadence.' };
      }
    }

    const template = config.dailyPost.template.trim();
    if (!template) {
      return { ok: false, message: 'Daily check-in template is empty.' };
    }

    await setRunStep(stats, 30, 'Preparing daily check-in post...');
    const postText =
      config.dailyPost.varyWithClaude && config.anthropicKeySaved
        ? await generateDailyPostVariation(config, template)
        : template;

    await setRunStep(stats, 60, 'Opening X composer...');
    const tabId = await getOrCreateXTab(config, stats, 'https://x.com/compose/post');
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 85, isDryRun ? 'Simulating daily check-in post...' : 'Publishing daily check-in post...');
    const res = await sendToTab<PostResult>(
      tabId,
      { type: 'PUBLISH_POST', postText, typingSpeed: config.typingSpeed, dryRun: isDryRun },
      publishTimeoutMs(postText),
    );

    if (!res.ok) {
      await appendLog({
        id: crypto.randomUUID(),
        timestamp: Date.now(),
        tweetId: `daily-${todayStr}`,
        tweetUrl: 'https://x.com/home',
        authorHandle: 'you',
        tweetSnippet: 'Daily Check-In Post',
        replyText: postText,
        niche: 'Daily Check-In',
        outcome: 'failed',
        error: res.message,
      });
      stats.status = 'error';
      stats.statusMessage = res.message;
      await saveStats(stats);
      return { ok: false, message: res.message };
    }

    if (!isDryRun) {
      stats.lastDailyPostDate = todayStr;
      const prev = (stats.recentDailyPostDates ?? []).filter((d) => d !== todayStr);
      prev.push(todayStr);
      stats.recentDailyPostDates = prev.slice(-7);
    }
    const doneAt = Date.now();
    stats.lastDailyPostAt = doneAt;
    stats.lastAnyActionAt = doneAt;
    stats.status = 'idle';
    stats.statusMessage = isDryRun ? 'Dry-run daily check-in complete.' : 'Daily check-in post published!';
    await saveStats(stats);

    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: `daily-${todayStr}`,
      tweetUrl: 'https://x.com/home',
      authorHandle: 'you',
      tweetSnippet: 'Daily Check-In Post',
      replyText: postText,
      niche: 'Daily Check-In',
      outcome: isDryRun ? 'dry_run' : 'sent',
      filterDetails: config.dailyPost.varyWithClaude ? 'Daily Check-In (varied by Haiku)' : 'Daily Check-In (exact template)',
    });

    await scheduleDailyPost(config, stats);
    return { ok: true, message: stats.statusMessage };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    stats.status = 'error';
    stats.statusMessage = msg;
    await saveStats(stats);
    return { ok: false, message: msg };
  } finally {
    clearInterval(keepAlive);
    if (stats.status === 'running') {
      stats.status = 'idle';
    }
    stats.runProgress = undefined;
    stats.runStep = undefined;
    await saveStats(stats);
    isRunningCycle = false;
  }
}

export async function scheduleMentions(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(MENTIONS_ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));

  if (!cfg.engagement?.replyToMentionsEnabled) {
    st.nextMentionAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  let delayMs: number;
  if (st.mentionRepliesSent >= cfg.engagement.maxMentionRepliesPerDay) {
    const tomorrow = new Date(now);
    tomorrow.setDate(tomorrow.getDate() + 1);
    tomorrow.setHours(cfg.activeHoursStart, 15, 0, 0);
    delayMs = Math.max(60_000, tomorrow.getTime() - now.getTime());
  } else if (!isWithinActiveHours(now, cfg.activeHoursStart, cfg.activeHoursEnd)) {
    delayMs = msUntilNextActiveWindow(now, cfg.activeHoursStart);
  } else {
    delayMs = (20 + Math.random() * 25) * 60_000;
  }

  const when = Date.now() + delayMs;
  st.nextMentionAt = when;
  await saveStats(st);
  await chrome.alarms.create(MENTIONS_ALARM_NAME, { when });
}

export async function scheduleFollowBack(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(FOLLOW_BACK_ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));

  if (!cfg.engagement?.followBackEnabled) {
    st.nextFollowBackAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  let delayMs: number;
  if (st.followBacksSent >= cfg.engagement.maxFollowBacksPerDay) {
    const tomorrow = new Date(now);
    tomorrow.setDate(tomorrow.getDate() + 1);
    tomorrow.setHours(cfg.activeHoursStart, 20, 0, 0);
    delayMs = Math.max(60_000, tomorrow.getTime() - now.getTime());
  } else if (!isWithinActiveHours(now, cfg.activeHoursStart, cfg.activeHoursEnd)) {
    delayMs = msUntilNextActiveWindow(now, cfg.activeHoursStart);
  } else {
    delayMs = (30 + Math.random() * 30) * 60_000;
  }

  const when = Date.now() + delayMs;
  st.nextFollowBackAt = when;
  await saveStats(st);
  await chrome.alarms.create(FOLLOW_BACK_ALARM_NAME, { when });
}

export async function reconcileMissedAlarms(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  if (isRunningCycle) return;
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));
  const cutoff = Date.now() - 60_000;

  const isOverdueOrMissing = async (alarmName: string, nextAt?: number): Promise<boolean> => {
    if (nextAt && nextAt < cutoff) return true;
    const alarm = await chrome.alarms.get?.(alarmName);
    if (!alarm) return true;
    return alarm.scheduledTime < cutoff;
  };

  if (cfg.enabled && (await isOverdueOrMissing(ALARM_NAME, st.nextRunAt))) {
    await scheduleNextRun(cfg, st);
  }
  if (cfg.handshake?.enabled && (await isOverdueOrMissing(HANDSHAKE_ALARM_NAME, st.nextHandshakeAt))) {
    await scheduleHandshake(cfg, st);
  }
  if (cfg.dailyPost?.enabled && (await isOverdueOrMissing(DAILY_POST_ALARM_NAME, st.nextDailyPostAt))) {
    await scheduleDailyPost(cfg, st);
  }
  if (cfg.engagement?.replyToMentionsEnabled && (await isOverdueOrMissing(MENTIONS_ALARM_NAME, st.nextMentionAt))) {
    await scheduleMentions(cfg, st);
  }
  if (cfg.engagement?.followBackEnabled && (await isOverdueOrMissing(FOLLOW_BACK_ALARM_NAME, st.nextFollowBackAt))) {
    await scheduleFollowBack(cfg, st);
  }
  if (analyticsAllowed(cfg) && cfg.engagement?.followerSyncEnabled && cfg.xHandle?.trim() && (await isOverdueOrMissing(FOLLOWER_SYNC_ALARM_NAME, st.nextFollowerSyncAt))) {
    await scheduleFollowerSync(cfg, st);
  }
  if (cfg.productPosts?.enabled && (await isOverdueOrMissing(PRODUCT_POST_ALARM_NAME, st.nextProductPostAt))) {
    await scheduleProductPost(cfg, st);
  }
}

export async function scheduleProductPost(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(PRODUCT_POST_ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));
  const pp = cfg.productPosts;

  if (!pp?.enabled) {
    st.nextProductPostAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  const sentToday = st.productPostsSent ?? 0;
  const candidateWindows: Array<{ start: number; end: number }> = [];

  if (sentToday < 2) {
    const mStart = parseTimeToTodayMs(pp.morningStart || '09:30', now);
    const mEnd = Math.max(mStart + 30 * 60_000, parseTimeToTodayMs(pp.morningEnd || '11:30', now));
    const eStart = parseTimeToTodayMs(pp.eveningStart || '19:00', now);
    const eEnd = Math.max(eStart + 30 * 60_000, parseTimeToTodayMs(pp.eveningEnd || '21:00', now));
    if (now.getTime() <= mEnd && sentToday === 0) candidateWindows.push({ start: mStart, end: mEnd });
    if (now.getTime() <= eEnd) candidateWindows.push({ start: eStart, end: eEnd });
  }

  let chosenWin = candidateWindows[0];
  if (!chosenWin) {
    const tomorrow = new Date(now);
    tomorrow.setDate(tomorrow.getDate() + 1);
    const mStart = parseTimeToTodayMs(pp.morningStart || '09:30', tomorrow);
    const mEnd = Math.max(mStart + 30 * 60_000, parseTimeToTodayMs(pp.morningEnd || '11:30', tomorrow));
    chosenWin = { start: mStart, end: mEnd };
  }

  const minTarget = Math.max(now.getTime() + 60_000, chosenWin.start);
  const when =
    minTarget >= chosenWin.end
      ? minTarget
      : minTarget + Math.floor(Math.random() * (chosenWin.end - minTarget));

  st.nextProductPostAt = when;
  await saveStats(st);
  await chrome.alarms.create(PRODUCT_POST_ALARM_NAME, { when });
}

export async function runProductPostCycle(
  trigger: 'alarm' | 'manual' = 'manual',
  requestedSlot?: PostSlot,
  requestedFormat?: PostFormat,
): Promise<{ ok: boolean; message: string; post?: QueuedPost }> {
  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  const pp = config.productPosts;

  if (!config.anthropicKeySaved) {
    return { ok: false, message: 'Missing Anthropic API key.' };
  }
  if (trigger === 'alarm' && !pp?.enabled) {
    return { ok: true, message: 'Product Posts disabled.' };
  }

  const slot: PostSlot =
    requestedSlot ?? (new Date().getHours() < 15 ? 'morning_tech' : 'evening_buildlog');
  const format: PostFormat =
    requestedFormat ?? (slot === 'morning_tech' ? 'breakdown' : 'build_in_public');

  const [bridgeCtx, recentTitles] = await Promise.all([
    fetchBridgeContext(pp?.bridgeUrl ?? ''),
    getRecentPostTitles(),
  ]);
  const { text: ctxText, sourceLabel } = composeContextSummary(config, bridgeCtx);
  const generated = await generateProductPost(config, ctxText, slot, format, recentTitles);
  const meta = POST_FORMAT_META[format];

  const queued: QueuedPost = {
    id: crypto.randomUUID(),
    createdAt: Date.now(),
    slot,
    format,
    driver: meta.driver,
    title: generated.title,
    postText: generated.postText,
    sourceSummary: sourceLabel,
  };

  if (pp?.publishMode === 'auto' && config.mode !== 'dry_run') {
    if (isRunningCycle) {
      await addToPostQueue(queued);
      if (pp.enabled) await scheduleProductPost(config, stats);
      return { ok: true, post: queued, message: `Busy — queued "${queued.title}" instead.` };
    }
    isRunningCycle = true;
    try {
      const tabId = await getOrCreateXTab(config, stats, 'https://x.com/compose/post');
      await sleep(800);
      await waitForTabComplete(tabId);
      await sleep(2000);
      const postRes = await sendToTab<PostResult>(
        tabId,
        { type: 'PUBLISH_POST', postText: queued.postText, typingSpeed: config.typingSpeed, dryRun: false },
        publishTimeoutMs(queued.postText),
      );
      if (!postRes.ok) {
        await addToPostQueue(queued);
        return { ok: false, message: `Auto-publish failed (${postRes.message}); saved to Drafts Queue.` };
      }
      stats.productPostsSent = (stats.productPostsSent ?? 0) + 1;
      stats.lastProductPostAt = Date.now();
      stats.lastAnyActionAt = Date.now();
      await saveStats(stats);
      await recordPublishedPostTitle(queued.title);
      await recordTrigger(stats, 'product_posts', trigger, 'sent', 1, 0, 1, queued.title);
      if (pp.enabled) await scheduleProductPost(config, stats);
      return { ok: true, post: queued, message: `Published product post: "${queued.title}".` };
    } finally {
      isRunningCycle = false;
    }
  }

  await addToPostQueue(queued);
  await recordTrigger(stats, 'product_posts', trigger, 'queued', 1, 0, 0, queued.title);
  if (pp?.enabled) await scheduleProductPost(config, stats);
  return { ok: true, post: queued, message: `Drafted "${queued.title}" to Post Queue.` };
}

/** How long a post approved in XRep Studio waits for a running cycle to finish before giving up. */
export const APPROVED_POST_WAIT_MS = 180_000;

/**
 * Posts text the owner approved in XRep Studio, from XRep's own background window, never from
 * the owner's tabs. Waits for a running cycle to finish first, so the two never share a tab.
 */
export async function publishApprovedXPost(
  postText: string,
  dryRun: boolean,
  waitMs = APPROVED_POST_WAIT_MS,
): Promise<PostResult> {
  const until = Date.now() + waitMs;
  while (isRunningCycle && Date.now() < until) await sleep(2000);
  if (isRunningCycle) return { ok: false, reason: 'error', message: 'XRep was busy for too long; try again from XRep Studio.' };

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  isRunningCycle = true;
  try {
    const tabId = await getOrCreateXTab(config, stats, 'https://x.com/compose/post');
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);
    return await sendToTab<PostResult>(
      tabId,
      {
        type: 'PUBLISH_POST',
        postText,
        typingSpeed: config.typingSpeed,
        dryRun,
      },
      publishTimeoutMs(postText),
    );
  } finally {
    isRunningCycle = false;
  }
}

/**
 * How long a post may take to type and send. Human typing is about 2 characters per burst, and
 * Chrome stretches each burst's pause to at least 1 second while XRep's window is hidden, so a
 * long post needs about half a second per character. Never less than the usual 90 seconds.
 */
export function publishTimeoutMs(postText: string): number {
  return Math.max(90_000, 30_000 + postText.length * 600);
}

export async function approveQueuedPost(
  id: string,
  editedText?: string,
): Promise<{ ok: boolean; message: string }> {
  const item = await removeFromPostQueue(id);
  if (!item) return { ok: false, message: 'Post draft not found.' };

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  const textToPost = (editedText ?? item.postText).trim();
  if (!textToPost) return { ok: false, message: 'Post text cannot be empty.' };

  if (isRunningCycle) {
    await addToPostQueue({ ...item, postText: textToPost });
    return { ok: false, message: 'Another XRep task is currently running. Try again in a moment.' };
  }

  isRunningCycle = true;
  try {
    const tabId = await getOrCreateXTab(config, stats, 'https://x.com/compose/post');
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);
    const isDryRun = config.mode === 'dry_run';
    const postRes = await sendToTab<PostResult>(
      tabId,
      { type: 'PUBLISH_POST', postText: textToPost, typingSpeed: config.typingSpeed, dryRun: isDryRun },
      publishTimeoutMs(textToPost),
    );
    if (!postRes.ok) {
      await addToPostQueue({ ...item, postText: textToPost });
      return { ok: false, message: postRes.message };
    }

    if (!isDryRun) {
      stats.productPostsSent = (stats.productPostsSent ?? 0) + 1;
    }
    stats.lastProductPostAt = Date.now();
    stats.lastAnyActionAt = Date.now();
    await saveStats(stats);
    await recordPublishedPostTitle(item.title);
    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: `post-${Date.now()}`,
      tweetUrl: 'https://x.com/home',
      authorHandle: config.xHandle || 'you',
      tweetSnippet: item.title,
      replyText: textToPost.slice(0, 140),
      niche: `${POST_FORMAT_META[item.format].label} (${item.driver})`,
      outcome: isDryRun ? 'dry_run' : 'sent',
      filterDetails: item.sourceSummary,
    });
    return { ok: true, message: isDryRun ? `Dry-run post "${item.title}" simulated.` : `Published "${item.title}"!` };
  } finally {
    isRunningCycle = false;
  }
}

export async function scanUrlForStudio(url: string): Promise<TweetCandidate[]> {
  if (isRunningCycle) return [];
  isRunningCycle = true;
  try {
    const config = await getConfig();
    const stats = await ensureTodayStats(config);
    const tabId = await getOrCreateXTab(config, stats, url);
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2500);
    const res = await sendToTab<ScanResult>(tabId, {
      type: 'SCAN_TWEETS',
      filters: { ...config.filters, minLikes: 0, maxAgeHours: 24, skipReplies: true },
      excludeTweetIds: [],
      cooldownHandles: [],
    });
    return res.ok ? res.tweets : [];
  } catch {
    return [];
  } finally {
    isRunningCycle = false;
  }
}

export async function scheduleFollowerSync(config?: ExtensionConfig, stats?: DailyStats): Promise<void> {
  await chrome.alarms.clear(FOLLOWER_SYNC_ALARM_NAME);
  const cfg = config ?? (await getConfig());
  const st = stats ?? (await ensureTodayStats(cfg));

  if (!analyticsAllowed(cfg) || !cfg.engagement?.followerSyncEnabled || !cfg.xHandle?.trim()) {
    st.nextFollowerSyncAt = undefined;
    await saveStats(st);
    return;
  }

  const now = new Date();
  const tracker = await getFollowerTrackerState();
  const todayStr = getLocalDateString(now);
  const syncedToday = tracker.history[0]?.date === todayStr;

  const target = new Date(now);
  if (syncedToday || now.getHours() >= 22) {
    target.setDate(target.getDate() + 1);
  }
  target.setHours(21, 30 + Math.floor(Math.random() * 25), 0, 0);
  const when = Math.max(Date.now() + 60_000, target.getTime());

  st.nextFollowerSyncAt = when;
  await saveStats(st);
  await chrome.alarms.create(FOLLOWER_SYNC_ALARM_NAME, { when });
}

export async function runFollowerSyncCycle(
  trigger: 'alarm' | 'manual' = 'manual',
): Promise<{ ok: boolean; message: string }> {
  if (isRunningCycle) {
    if (trigger === 'alarm') await scheduleFollowerSync();
    return { ok: false, message: 'Another XRep task is currently running.' };
  }
  isRunningCycle = true;
  const keepAlive = setInterval(() => {
    chrome.runtime.getPlatformInfo(() => {});
  }, 15000);

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  let scheduledNext = false;

  try {
    if (!analyticsAllowed(config)) {
      return { ok: true, message: 'Analytics off: follower sync skipped.' };
    }
    const cleanHandle = (config.xHandle ?? '').trim().replace(/^@/, '');
    if (!cleanHandle) {
      return { ok: false, message: 'Set your X handle in Settings first to sync followers.' };
    }
    if (trigger === 'alarm' && !config.engagement?.followerSyncEnabled) {
      return { ok: true, message: 'Follower sync disabled.' };
    }

    await setRunStep(stats, 20, `Opening @${cleanHandle}'s followers list...`);
    const tabId = await getOrCreateXTab(config, stats, `https://x.com/${cleanHandle}/followers`);
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2500);

    await setRunStep(stats, 55, 'Scanning followers list...');
    const scanRes = await sendToTab<FollowerScanResult>(tabId, {
      type: 'SCAN_FOLLOWERS',
      maxFollowersToScan: 1500,
    });

    if (!scanRes.ok) {
      if (scanRes.reason === 'challenge' || scanRes.reason === 'rate_limited' || scanRes.reason === 'logged_out') {
        await pauseForSafety(
          config,
          stats,
          scanRes.reason === 'challenge' ? 'paused_challenge' : scanRes.reason === 'rate_limited' ? 'paused_rate_limit' : 'paused_logged_out',
          scanRes.message,
        );
        scheduledNext = true;
      }
      return { ok: false, message: scanRes.message };
    }

    const tracker = await getFollowerTrackerState();
    const prevSet = new Set(tracker.snapshot.map((h) => h.toLowerCase()));
    const currMap = new Map(scanRes.handles.map((h) => [h.toLowerCase(), h]));

    const newFollowers =
      tracker.snapshot.length === 0
        ? []
        : scanRes.handles.filter((h) => !prevSet.has(h.toLowerCase()));
    // Only compute unfollowers if the scroll reached the end of the followers list
    const unfollowers =
      tracker.snapshot.length > 0 && scanRes.complete
        ? tracker.snapshot.filter((h) => !currMap.has(h.toLowerCase()))
        : [];

    const nowMs = Date.now();
    const todayStr = getLocalDateString(new Date(nowMs));
    const entry = {
      date: todayStr,
      syncedAt: nowMs,
      totalCount: scanRes.handles.length,
      newFollowers,
      unfollowers,
      complete: scanRes.complete,
    };

    const existingIdx = tracker.history.findIndex((e) => e.date === todayStr);
    if (existingIdx >= 0) {
      tracker.history[existingIdx] = entry;
    } else {
      tracker.history.unshift(entry);
    }

    if (scanRes.complete || tracker.snapshot.length === 0) {
      tracker.snapshot = scanRes.handles;
    } else {
      // Partial scan: merge newly seen handles without dropping unseen ones
      const merged = new Map(tracker.snapshot.map((h) => [h.toLowerCase(), h]));
      for (const h of scanRes.handles) merged.set(h.toLowerCase(), h);
      tracker.snapshot = Array.from(merged.values());
    }
    tracker.lastSyncedAt = nowMs;
    await saveFollowerTrackerState(tracker);

    stats.status = 'idle';
    const summaryMsg =
      prevSet.size === 0
        ? `Baseline saved: ${scanRes.handles.length} followers.`
        : `Follower sync: +${newFollowers.length} new, -${unfollowers.length} unfollowed (${scanRes.handles.length} total${scanRes.complete ? '' : ', partial scan'}).`;
    stats.statusMessage = summaryMsg;
    await saveStats(stats);

    if (config.engagement?.followerSyncEnabled) {
      await scheduleFollowerSync(config, stats);
      scheduledNext = true;
    }
    return { ok: true, message: summaryMsg };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    stats.status = 'error';
    stats.statusMessage = msg;
    await saveStats(stats);
    return { ok: false, message: msg };
  } finally {
    clearInterval(keepAlive);
    if (stats.status === 'running') stats.status = 'idle';
    stats.runProgress = undefined;
    stats.runStep = undefined;
    await saveStats(stats);
    if (
      !scheduledNext &&
      analyticsAllowed(config) &&
      config.engagement?.followerSyncEnabled &&
      config.xHandle?.trim() &&
      (trigger === 'alarm' || (stats.nextFollowerSyncAt && stats.nextFollowerSyncAt <= Date.now()))
    ) {
      await scheduleFollowerSync(config, stats);
    }
    isRunningCycle = false;
  }
}

export async function runMentionsCycle(trigger: 'alarm' | 'manual' = 'manual'): Promise<{ ok: boolean; message: string }> {
  if (isRunningCycle) {
    if (trigger === 'alarm') await scheduleMentions();
    return { ok: false, message: 'Another XRep task is currently running.' };
  }
  isRunningCycle = true;
  const keepAlive = setInterval(() => {
    chrome.runtime.getPlatformInfo(() => {});
  }, 15000);

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  let scheduledNext = false;

  try {
    if (trigger === 'alarm') {
      if (!config.engagement.replyToMentionsEnabled) return { ok: true, message: 'Mentions disabled.' };
      if (!isWithinActiveHours(new Date(), config.activeHoursStart, config.activeHoursEnd)) {
        await scheduleMentions(config, stats);
        scheduledNext = true;
        return { ok: true, message: 'Outside active hours.' };
      }
      if (isTrackBlockedBySpacingOrCooldown(stats)) {
        await deferAlarmShort(MENTIONS_ALARM_NAME, stats, 'nextMentionAt');
        scheduledNext = true;
        await recordTrigger(stats, 'mentions', trigger, 'deferred', 0, 0, 0, 'Inter-track spacing / cooldown');
        return { ok: true, message: 'Deferred mentions for inter-track spacing / cooldown.' };
      }
    }
    if (!config.anthropicKeySaved) {
      return { ok: false, message: 'Missing Anthropic API key.' };
    }
    if (stats.mentionRepliesSent >= config.engagement.maxMentionRepliesPerDay) {
      if (config.engagement.replyToMentionsEnabled) {
        await scheduleMentions(config, stats);
        scheduledNext = true;
      }
      return { ok: true, message: `Daily mention reply cap (${config.engagement.maxMentionRepliesPerDay}) reached.` };
    }

    await setRunStep(stats, 20, 'Checking X notifications/mentions...');
    const tabId = await getOrCreateXTab(config, stats, 'https://x.com/notifications/mentions');
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2500);

    const excludeTweetIds = await getRepliedTweetIds();
    const scanRes = await sendToTab<ScanResult>(tabId, {
      type: 'SCAN_MENTIONS',
      excludeTweetIds,
      maxAgeHours: config.filters.maxAgeHours,
    });

    if (!scanRes.ok) {
      if (scanRes.reason === 'challenge' || scanRes.reason === 'rate_limited' || scanRes.reason === 'logged_out') {
        await pauseForSafety(
          config,
          stats,
          scanRes.reason === 'challenge' ? 'paused_challenge' : scanRes.reason === 'rate_limited' ? 'paused_rate_limit' : 'paused_logged_out',
          scanRes.message,
        );
        scheduledNext = true;
      }
      return { ok: false, message: scanRes.message };
    }

    if (scanRes.tweets.length === 0) {
      stats.status = 'idle';
      stats.statusMessage = 'No new mentions/comments to reply to.';
      await saveStats(stats);
      await recordTrigger(stats, 'mentions', trigger, 'skipped', 0, 0, 0, stats.statusMessage);
      return { ok: true, message: stats.statusMessage };
    }

    const chosen = scanRes.tweets[0];
    await setRunStep(stats, 55, `Drafting reply back to @${chosen.authorHandle}...`);
    const replyText = await generateMentionReply(config, chosen);
    if (replyText === null) {
      // Hostile, "you're a bot", or spam: no reply, and never pick this comment again.
      await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
      stats.status = 'idle';
      stats.statusMessage = `Skipped @${chosen.authorHandle}'s comment: hostile or about automation.`;
      await saveStats(stats);
      await recordTrigger(stats, 'mentions', trigger, 'skipped', 0, 0, 0, stats.statusMessage);
      return { ok: true, message: stats.statusMessage };
    }

    await setRunStep(stats, 78, `Opening @${chosen.authorHandle}'s comment...`);
    await navigateAutomationTab(tabId, chosen.url);
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 90, isDryRun ? `Simulating reply to @${chosen.authorHandle}...` : `Replying back to @${chosen.authorHandle}...`);
    const postRes = await postReplyWithFallback(tabId, stats, config, chosen, replyText, isDryRun);

    if (!postRes.ok) {
      // Recorded and reported like the other tracks; before, a failed mention reply left no trace.
      await appendLog({
        id: crypto.randomUUID(),
        timestamp: Date.now(),
        tweetId: chosen.tweetId,
        tweetUrl: chosen.url,
        authorHandle: chosen.authorHandle,
        tweetSnippet: chosen.text.slice(0, 120),
        replyText,
        niche: 'Mention Reply',
        outcome: 'failed',
        error: postRes.message,
      });
      stats.status = 'error';
      stats.statusMessage = `Reply to @${chosen.authorHandle} failed: ${postRes.message}`;
      await saveStats(stats);
      await recordTrigger(stats, 'mentions', trigger, 'failed', 1, 0, 0, postRes.message);
      return { ok: false, message: postRes.message };
    }

    await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
    const doneAt = Date.now();
    stats.lastMentionAt = doneAt;
    stats.lastAnyActionAt = doneAt;
    if (!isDryRun) {
      stats.mentionRepliesSent += 1;
    }
    stats.status = 'idle';
    stats.statusMessage = `Replied back to @${chosen.authorHandle}'s comment.`;
    await saveStats(stats);

    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: chosen.tweetId,
      tweetUrl: chosen.url,
      authorHandle: chosen.authorHandle,
      tweetSnippet: chosen.text.slice(0, 120),
      replyText,
      niche: 'Mention Reply',
      outcome: isDryRun ? 'dry_run' : 'sent',
      filterDetails: 'Reply back to comment/mention',
    });

    await recordTrigger(stats, 'mentions', trigger, isDryRun ? 'dry_run' : 'sent', scanRes.tweets.length, 0, isDryRun ? 0 : 1);
    if (config.engagement.replyToMentionsEnabled) {
      await scheduleMentions(config, stats);
      scheduledNext = true;
    }
    return { ok: true, message: stats.statusMessage };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    stats.status = 'error';
    stats.statusMessage = msg;
    await saveStats(stats);
    return { ok: false, message: msg };
  } finally {
    clearInterval(keepAlive);
    if (stats.status === 'running') stats.status = 'idle';
    stats.runProgress = undefined;
    stats.runStep = undefined;
    await saveStats(stats);
    if (
      !scheduledNext &&
      config.engagement.replyToMentionsEnabled &&
      (trigger === 'alarm' || (stats.nextMentionAt && stats.nextMentionAt <= Date.now()))
    ) {
      await scheduleMentions(config, stats);
    }
    isRunningCycle = false;
  }
}

export async function runFollowBackCycle(trigger: 'alarm' | 'manual' = 'manual'): Promise<{ ok: boolean; message: string }> {
  if (isRunningCycle) {
    if (trigger === 'alarm') await scheduleFollowBack();
    return { ok: false, message: 'Another XRep task is currently running.' };
  }
  isRunningCycle = true;
  const keepAlive = setInterval(() => {
    chrome.runtime.getPlatformInfo(() => {});
  }, 15000);

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  let scheduledNext = false;

  try {
    if (trigger === 'alarm') {
      if (!config.engagement.followBackEnabled) return { ok: true, message: 'Follow-back disabled.' };
      if (!isWithinActiveHours(new Date(), config.activeHoursStart, config.activeHoursEnd)) {
        await scheduleFollowBack(config, stats);
        scheduledNext = true;
        return { ok: true, message: 'Outside active hours.' };
      }
      if (isTrackBlockedBySpacingOrCooldown(stats)) {
        await deferAlarmShort(FOLLOW_BACK_ALARM_NAME, stats, 'nextFollowBackAt');
        scheduledNext = true;
        await recordTrigger(stats, 'follow_back', trigger, 'deferred', 0, 0, 0, 'Inter-track spacing / cooldown');
        return { ok: true, message: 'Deferred follow-back for inter-track spacing / cooldown.' };
      }
    }
    const remaining = config.engagement.maxFollowBacksPerDay - stats.followBacksSent;
    if (remaining <= 0) {
      if (config.engagement.followBackEnabled) {
        await scheduleFollowBack(config, stats);
        scheduledNext = true;
      }
      return { ok: true, message: `Daily follow-back cap (${config.engagement.maxFollowBacksPerDay}) reached.` };
    }

    // The followers list shows "Follow back" on everyone the owner does not follow yet.
    const ownHandle = (config.xHandle ?? '').trim().replace(/^@/, '');
    const followBackUrl = ownHandle ? `https://x.com/${ownHandle}/followers` : 'https://x.com/notifications';
    await setRunStep(stats, 35, ownHandle ? 'Checking your followers...' : 'Checking followers in Notifications...');
    const tabId = await getOrCreateXTab(config, stats, followBackUrl);
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2500);

    const isDryRun = config.mode === 'dry_run';
    const maxBatch = Math.min(2, remaining);
    await setRunStep(stats, 75, isDryRun ? 'Simulating follow-backs...' : 'Following back new followers...');
    const res = await sendToTab<FollowBackResult>(tabId, {
      type: 'FOLLOW_BACK_FOLLOWERS',
      maxCount: maxBatch,
      dryRun: isDryRun,
    });

    if (!res.ok) {
      if (res.reason === 'rate_limited' || res.reason === 'challenge' || res.reason === 'logged_out') {
        await pauseForSafety(
          config,
          stats,
          res.reason === 'challenge' ? 'paused_challenge' : res.reason === 'rate_limited' ? 'paused_rate_limit' : 'paused_logged_out',
          res.message,
        );
        scheduledNext = true;
      }
      return { ok: false, message: res.message };
    }

    if (res.followedHandles.length === 0) {
      stats.status = 'idle';
      stats.statusMessage = 'No new followers with Follow Back button found.';
      await saveStats(stats);
      await recordTrigger(stats, 'follow_back', trigger, 'skipped', 0, 0, 0, stats.statusMessage);
      return { ok: true, message: stats.statusMessage };
    }

    if (!isDryRun) {
      stats.followBacksSent += res.followedHandles.length;
    }
    const doneAt = Date.now();
    stats.lastFollowBackAt = doneAt;
    stats.lastAnyActionAt = doneAt;
    stats.status = 'idle';
    stats.statusMessage = `${isDryRun ? 'Dry-run follow-back' : 'Followed back'}: ${res.followedHandles.map((h) => '@' + h).join(', ')}`;
    await saveStats(stats);

    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: `followback-${Date.now()}`,
      tweetUrl: 'https://x.com/notifications',
      authorHandle: res.followedHandles[0],
      tweetSnippet: 'Follow-Back',
      replyText: `Followed back: ${res.followedHandles.map((h) => '@' + h).join(', ')}`,
      niche: 'Follow Back',
      outcome: isDryRun ? 'dry_run' : 'sent',
      filterDetails: `Today: ${stats.followBacksSent}/${config.engagement.maxFollowBacksPerDay}`,
    });

    await recordTrigger(stats, 'follow_back', trigger, isDryRun ? 'dry_run' : 'sent', res.followedHandles.length, 0, isDryRun ? 0 : res.followedHandles.length);
    if (config.engagement.followBackEnabled) {
      await scheduleFollowBack(config, stats);
      scheduledNext = true;
    }
    return { ok: true, message: stats.statusMessage };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    stats.status = 'error';
    stats.statusMessage = msg;
    await saveStats(stats);
    return { ok: false, message: msg };
  } finally {
    clearInterval(keepAlive);
    if (stats.status === 'running') stats.status = 'idle';
    stats.runProgress = undefined;
    stats.runStep = undefined;
    await saveStats(stats);
    if (
      !scheduledNext &&
      config.engagement.followBackEnabled &&
      (trigger === 'alarm' || (stats.nextFollowBackAt && stats.nextFollowBackAt <= Date.now()))
    ) {
      await scheduleFollowBack(config, stats);
    }
    isRunningCycle = false;
  }
}

interface PickedCandidate {
  candidate: TweetCandidate;
  followers: number | null;
}

async function pickCandidateMatchingFollowers(
  tabId: number,
  candidates: TweetCandidate[],
  config: ExtensionConfig,
  stats: DailyStats,
  nicheLabel: string,
  excludeIds: Set<string> = new Set(),
): Promise<PickedCandidate | null> {
  const minF = config.filters.minFollowers ?? 0;
  const maxF = config.filters.maxFollowers ?? 0;
  // Sort newest posts first, then shuffle within the top 8 freshest candidates
  const newestFirst = candidates
    .filter((c) => !excludeIds.has(c.tweetId))
    .sort((a, b) => {
      const ta = Date.parse(a.timestampIso) || 0;
      const tb = Date.parse(b.timestampIso) || 0;
      return tb - ta;
    });
  const pool = newestFirst.slice(0, Math.min(8, newestFirst.length)).sort(() => Math.random() - 0.5);

  // With analytics off, the follower range is not enforced: no profile visits for follower counts.
  if (!analyticsAllowed(config) || (minF <= 0 && maxF <= 0)) {
    return pool[0] ? { candidate: pool[0], followers: null } : null;
  }

  let checked = 0;
  for (const cand of pool) {
    if (checked >= 4) break;
    checked += 1;

    let followers =
      typeof cand.authorFollowers === 'number'
        ? cand.authorFollowers
        : await getCachedFollowerCount(cand.authorHandle);
    if (typeof cand.authorFollowers === 'number') {
      await setCachedFollowerCount(cand.authorHandle, cand.authorFollowers);
    }
    if (followers === null) {
      await setRunStep(stats, 58, `Checking @${cand.authorHandle} followers...`);
      await navigateAutomationTab(tabId, `https://x.com/${cand.authorHandle}`);
      await sleep(800);
      await waitForTabComplete(tabId);
      const res = await sendToTab<FollowerCountResult>(tabId, {
        type: 'GET_FOLLOWER_COUNT',
        handle: cand.authorHandle,
      }, 15000);
      if (!res.ok) continue;
      followers = res.followers;
      await setCachedFollowerCount(cand.authorHandle, followers);
    }

    if ((minF > 0 && followers < minF) || (maxF > 0 && followers > maxF)) {
      await appendLog({
        id: crypto.randomUUID(),
        timestamp: Date.now(),
        tweetId: cand.tweetId,
        tweetUrl: cand.url,
        authorHandle: cand.authorHandle,
        tweetSnippet: cand.text.slice(0, 120),
        replyText: '—',
        niche: nicheLabel,
        outcome: 'skipped',
        filterDetails: `Followers: ${followers.toLocaleString()} (outside ${minF.toLocaleString()}–${maxF.toLocaleString()})`,
      });
      continue;
    }
    return { candidate: cand, followers };
  }

  return null;
}

async function pauseForSafety(
  config: ExtensionConfig,
  stats: DailyStats,
  status: DailyStats['status'],
  message: string,
): Promise<void> {
  // Say why automation was switched off: the status line is overwritten by the next run.
  await sendDebugLog('WARN', 'automation', `Automation switched off (${status}): ${message}`).catch(() => undefined);
  // The Automation switch alone stops every track. The track switches are the owner's choices in the
  // Mac app; they used to be switched off here too, and stayed off after Automation came back on.
  config.enabled = false;
  await updateConfig((c) => {
    c.enabled = false;
  });
  stats.status = status;
  stats.statusMessage = message;
  stats.nextRunAt = undefined;
  stats.nextHandshakeAt = undefined;
  stats.nextDailyPostAt = undefined;
  stats.nextMentionAt = undefined;
  stats.nextFollowBackAt = undefined;
  stats.nextFollowerSyncAt = undefined;
  stats.nextProductPostAt = undefined;
  if (status === 'paused_rate_limit') {
    stats.cooldownUntil = Date.now() + 2 * 3600 * 1000;
  }
  await saveStats(stats);
  await Promise.all([
    chrome.alarms.clear(ALARM_NAME),
    chrome.alarms.clear(HANDSHAKE_ALARM_NAME),
    chrome.alarms.clear(DAILY_POST_ALARM_NAME),
    chrome.alarms.clear(MENTIONS_ALARM_NAME),
    chrome.alarms.clear(FOLLOW_BACK_ALARM_NAME),
    chrome.alarms.clear(FOLLOWER_SYNC_ALARM_NAME),
    chrome.alarms.clear(PRODUCT_POST_ALARM_NAME),
  ]);
}

async function setRunStep(stats: DailyStats, progress: number, step: string): Promise<void> {
  stats.status = 'running';
  stats.runProgress = progress;
  stats.runStep = step;
  stats.statusMessage = step;
  await saveStats(stats);
}

export async function runCycle(trigger: 'alarm' | 'manual'): Promise<void> {
  if (isRunningCycle) {
    if (trigger === 'alarm') {
      const cfg = await getConfig();
      const st = await ensureTodayStats(cfg);
      await deferAlarmShort(ALARM_NAME, st, 'nextRunAt');
      await recordTrigger(st, 'auto_reply', trigger, 'deferred', 0, 0, 0, 'Another cycle was running');
    }
    return;
  }
  isRunningCycle = true;

  // Keep MV3 service worker alive while runCycle is active
  const keepAlive = setInterval(() => {
    chrome.runtime.getPlatformInfo(() => {});
  }, 15000);

  const config = await getConfig();
  const stats = await ensureTodayStats(config);

  try {
    if (trigger === 'alarm') {
      if (!config.enabled) return;
      if (!isWithinActiveHours(new Date(), config.activeHoursStart, config.activeHoursEnd)) {
        await scheduleNextRun(config, stats);
        return;
      }
      if (isTrackBlockedBySpacingOrCooldown(stats)) {
        await deferAlarmShort(ALARM_NAME, stats, 'nextRunAt');
        await recordTrigger(stats, 'auto_reply', trigger, 'deferred', 0, 0, 0, 'Inter-track spacing / cooldown');
        return;
      }
      if (stats.repliesSent >= stats.todayTarget) {
        stats.status = 'idle';
        stats.statusMessage = `Daily target (${stats.todayTarget}) reached.`;
        await scheduleNextRun(config, stats);
        // Reported, so a track that stops for the day is visible in the Mac log (Dec 17 2026: 3 silent hours).
        await recordTrigger(stats, 'auto_reply', trigger, 'skipped', 0, 0, 0, `Daily target reached (${stats.repliesSent}/${stats.todayTarget}).`);
        return;
      }
    }

    if (!config.anthropicKeySaved) {
      stats.status = 'error';
      stats.statusMessage = 'Missing Anthropic API key. Add it in Settings.';
      await saveStats(stats);
      await recordTrigger(stats, 'auto_reply', trigger, 'failed', 0, 0, 0, stats.statusMessage);
      return;
    }

    stats.lastRunAt = Date.now();
    const MAX_ATTEMPTS = 3;
    let tabId: number | undefined;
    let chosen: TweetCandidate | undefined;
    let replyText: string | null = null;
    let targetLabel = '';
    let filterSummary = '';
    let lastSkipMessage = 'No eligible posts found.';

    for (let attempt = 1; attempt <= MAX_ATTEMPTS; attempt++) {
      const target = pickRandomTarget(config);
      targetLabel = target.label;
      await setRunStep(
        stats,
        15,
        attempt === 1 ? `Opening "${target.label}" on X...` : `Retrying another niche "${target.label}" (${attempt}/${MAX_ATTEMPTS})...`,
      );

      tabId = await getOrCreateXTab(config, stats, target.url);
      await waitForTabComplete(tabId);

      await setRunStep(stats, 35, 'Reading feed...');
      await sleep(2500 + Math.random() * 2500);

      await setRunStep(stats, 50, `Scanning posts in "${target.label}"...`);
      const [excludeTweetIds, rawCooldownHandles] = await Promise.all([
        getRepliedTweetIds(),
        getActiveCooldownHandles(config.filters.authorCooldownHours),
      ]);
      const ownHandle = (config.xHandle ?? '').trim().replace(/^@/, '').toLowerCase();
      const cooldownHandles = ownHandle ? [...rawCooldownHandles, ownHandle] : rawCooldownHandles;

      const scanRes = await sendToTab<ScanResult>(tabId, {
        type: 'SCAN_TWEETS',
        filters: config.filters,
        excludeTweetIds,
        cooldownHandles,
      });

      if (!scanRes.ok) {
        if (scanRes.reason === 'challenge') {
          await pauseForSafety(config, stats, 'paused_challenge', scanRes.message);
          return;
        }
        if (scanRes.reason === 'rate_limited') {
          await pauseForSafety(config, stats, 'paused_rate_limit', scanRes.message);
          return;
        }
        if (scanRes.reason === 'logged_out') {
          await pauseForSafety(config, stats, 'paused_logged_out', scanRes.message);
          return;
        }
        stats.status = 'error';
        stats.statusMessage = scanRes.message;
        await saveStats(stats);
        await scheduleNextRun(config, stats);
        await recordTrigger(stats, 'auto_reply', trigger, 'failed', 0, 0, 0, `Scan failed: ${scanRes.message}`);
        return;
      }

      if (scanRes.tweets.length === 0) {
        lastSkipMessage = `No eligible posts found for "${target.label}". ${scanRes.diagnostics ?? ''}`.trim();
        continue;
      }

      const triedOnPage = new Set<string>();
      for (let candIdx = 0; candIdx < 3; candIdx++) {
        const picked = await pickCandidateMatchingFollowers(tabId, scanRes.tweets, config, stats, target.label, triedOnPage);
        if (!picked) {
          if (candIdx === 0) {
            lastSkipMessage = `No posts matched follower range (${config.filters.minFollowers}–${config.filters.maxFollowers}) in "${target.label}".`;
          }
          break;
        }

        const candidate = picked.candidate;
        triedOnPage.add(candidate.tweetId);
        const ageHours = candidate.timestampIso
          ? ((Date.now() - Date.parse(candidate.timestampIso)) / 3600000).toFixed(1)
          : '?';
        let summary = `Followers: ${picked.followers !== null ? picked.followers.toLocaleString() : 'any'} · Age: ${ageHours}h · Likes: ${candidate.likeCount} · Candidates: ${scanRes.tweets.length}`;
        let detectedIntent: PostIntent | undefined;
        let viralityScore: number | undefined;

        if (config.typesafeKeySaved) {
          await setRunStep(stats, 65, `Evaluating @${candidate.authorHandle} post with Jev...`);
          const jev = await evaluatePostWithJev(bridgeUrlFor(config), candidate, config.niches);
          summary = `${summary} · ${jev.summary}`;
          detectedIntent = jev.intent;
          viralityScore = jev.virality;
          if (!jev.relevant) {
            await recordRepliedTweet(candidate.tweetId, candidate.authorHandle);
            await appendLog({
              id: crypto.randomUUID(),
              timestamp: Date.now(),
              tweetId: candidate.tweetId,
              tweetUrl: candidate.url,
              authorHandle: candidate.authorHandle,
              tweetSnippet: candidate.text.slice(0, 120),
              replyText: '—',
              niche: target.label,
              outcome: 'skipped',
              filterDetails: summary,
            });
            lastSkipMessage = `Jev skipped post by @${candidate.authorHandle} (${jev.intent}).`;
            continue;
          }
        }

        await setRunStep(stats, 70, `Drafting reply to @${candidate.authorHandle} with Haiku...`);
        const draft = await generateReply(config, candidate, fetch, detectedIntent, viralityScore);
        if (!draft) {
          await recordRepliedTweet(candidate.tweetId, candidate.authorHandle);
          await appendLog({
            id: crypto.randomUUID(),
            timestamp: Date.now(),
            tweetId: candidate.tweetId,
            tweetUrl: candidate.url,
            authorHandle: candidate.authorHandle,
            tweetSnippet: candidate.text.slice(0, 120),
            replyText: '—',
            niche: target.label,
            outcome: 'skipped',
            filterDetails: `${summary} · Haiku relevance: off-topic (SKIP)`,
          });
          lastSkipMessage = `Skipped off-topic post by @${candidate.authorHandle}.`;
          continue;
        }

        chosen = candidate;
        replyText = draft;
        filterSummary = summary;
        break;
      }
      if (chosen) break;
    }

    if (!chosen || !replyText || !tabId) {
      stats.status = 'idle';
      stats.statusMessage = lastSkipMessage;
      await saveStats(stats);
      await recordTrigger(stats, 'auto_reply', trigger, 'skipped', 0, 1, 0, lastSkipMessage);
      if (config.enabled) await scheduleNextRun(config, stats);
      return;
    }
    const target = { label: targetLabel };

    if (config.mode === 'approval') {
      await addToQueue({
        id: crypto.randomUUID(),
        createdAt: Date.now(),
        tweetId: chosen.tweetId,
        tweetUrl: chosen.url,
        authorHandle: chosen.authorHandle,
        tweetText: chosen.text,
        replyText,
        niche: target.label,
      });
      await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
      await appendLog({
        id: crypto.randomUUID(),
        timestamp: Date.now(),
        tweetId: chosen.tweetId,
        tweetUrl: chosen.url,
        authorHandle: chosen.authorHandle,
        tweetSnippet: chosen.text.slice(0, 120),
        replyText,
        niche: target.label,
        outcome: 'queued',
        filterDetails: `${filterSummary} · Haiku relevance: pass`,
      });
      stats.status = 'idle';
      stats.statusMessage = `Queued reply for @${chosen.authorHandle}`;
      await saveStats(stats);
      await recordTrigger(stats, 'auto_reply', trigger, 'queued', 1, 0, 0, `@${chosen.authorHandle}`);
      if (config.enabled) await scheduleNextRun(config, stats);
      return;
    }

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 82, `Opening @${chosen.authorHandle}'s post...`);
    await navigateAutomationTab(tabId, chosen.url);
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    await setRunStep(
      stats,
      92,
      isDryRun ? `Simulating reply to @${chosen.authorHandle}...` : `Typing & sending reply to @${chosen.authorHandle}...`,
    );
    const postRes = await postReplyWithFallback(tabId, stats, config, chosen, replyText, isDryRun);

    if (!postRes.ok) {
      if (postRes.reason === 'challenge') {
        await pauseForSafety(config, stats, 'paused_challenge', postRes.message);
        return;
      }
      if (postRes.reason === 'rate_limited') {
        await pauseForSafety(config, stats, 'paused_rate_limit', postRes.message);
        return;
      }
      if (postRes.reason === 'logged_out') {
        await pauseForSafety(config, stats, 'paused_logged_out', postRes.message);
        return;
      }
      await appendLog({
        id: crypto.randomUUID(),
        timestamp: Date.now(),
        tweetId: chosen.tweetId,
        tweetUrl: chosen.url,
        authorHandle: chosen.authorHandle,
        tweetSnippet: chosen.text.slice(0, 120),
        replyText,
        niche: target.label,
        outcome: 'failed',
        filterDetails: filterSummary,
        error: postRes.message,
      });
      // Don't pick this post again: a post that could not take a reply (limited replies, missing
      // composer) failed again on every later run. This also starts the author's cooldown.
      await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
      stats.status = 'error';
      stats.statusMessage = postRes.message;
      await saveStats(stats);
      if (config.enabled) await scheduleNextRun(config, stats);
      return;
    }

    await recordRepliedTweet(chosen.tweetId, chosen.authorHandle);
    const doneAt = Date.now();
    stats.lastRunAt = doneAt;
    stats.lastAnyActionAt = doneAt;
    if (!isDryRun) {
      stats.repliesSent += 1;
    }
    stats.status = 'idle';
    stats.statusMessage = isDryRun
      ? `Dry-run simulated reply to @${chosen.authorHandle}`
      : `Replied to @${chosen.authorHandle}`;
    await saveStats(stats);

    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: chosen.tweetId,
      tweetUrl: chosen.url,
      authorHandle: chosen.authorHandle,
      tweetSnippet: chosen.text.slice(0, 120),
      replyText,
      niche: target.label,
      outcome: isDryRun ? 'dry_run' : 'sent',
      filterDetails: `${filterSummary} · Haiku relevance: pass`,
    });

    await recordTrigger(stats, 'auto_reply', trigger, isDryRun ? 'dry_run' : 'sent', 1, 0, isDryRun ? 0 : 1);
    if (config.enabled) {
      await scheduleNextRun(config, stats);
    }
  } catch (err) {
    stats.status = 'error';
    stats.statusMessage = err instanceof Error ? err.message : String(err);
    await saveStats(stats);
    if (config.enabled) {
      await scheduleNextRun(config, stats);
    }
  } finally {
    clearInterval(keepAlive);
    if (stats.status === 'running') {
      stats.status = 'idle';
    }
    stats.runProgress = undefined;
    stats.runStep = undefined;
    await saveStats(stats);
    isRunningCycle = false;
  }
}

export async function approveQueuedReply(id: string, editedText?: string): Promise<{ ok: boolean; message: string }> {
  const item = await removeFromQueue(id);
  if (!item) return { ok: false, message: 'Queued item not found.' };

  const config = await getConfig();
  const stats = await ensureTodayStats(config);
  const textToSend = (editedText ?? item.replyText).trim();

  try {
    const tabId = await getOrCreateXTab(config, stats, item.tweetUrl);
    await waitForTabComplete(tabId);
    await sleep(2500);

    const postRes = await postReplyWithFallback(tabId, stats, config, item, textToSend, false);

    if (!postRes.ok) {
      // Put it back (with any edit) so the owner can try again; it used to be lost here.
      await addToQueue({ ...item, replyText: textToSend });
      return { ok: false, message: postRes.message };
    }

    stats.repliesSent += 1;
    await saveStats(stats);
    await appendLog({
      id: crypto.randomUUID(),
      timestamp: Date.now(),
      tweetId: item.tweetId,
      tweetUrl: item.tweetUrl,
      authorHandle: item.authorHandle,
      tweetSnippet: item.tweetText.slice(0, 120),
      replyText: textToSend,
      niche: item.niche,
      outcome: 'sent',
    });
    return { ok: true, message: `Reply sent to @${item.authorHandle}.` };
  } catch (err) {
    await addToQueue({ ...item, replyText: textToSend });  // a thrown error (tab closed, timeout) keeps it too
    return { ok: false, message: err instanceof Error ? err.message : String(err) };
  }
}
