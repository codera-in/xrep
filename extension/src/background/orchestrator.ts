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
  saveConfig,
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

async function getOrCreateXTab(config: ExtensionConfig, stats: DailyStats, url: string): Promise<number> {
  if (config.reuseBackgroundTab && stats.managedTabId) {
    try {
      const existing = await chrome.tabs.get(stats.managedTabId);
      if (existing.id) {
        await chrome.tabs.update(existing.id, { url });
        return existing.id;
      }
    } catch {
      // Tab was closed; fall through to create a new one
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

async function sendToTab<T>(tabId: number, message: ContentMessage, timeoutMs = 45000): Promise<T> {
  return Promise.race([
    chrome.tabs.sendMessage(tabId, message) as Promise<T>,
    new Promise<T>((_, reject) =>
      setTimeout(() => reject(new Error(`Content script timed out on ${message.type}`)), timeoutMs),
    ),
  ]);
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

  if (!cfg.dailyPost?.enabled) {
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

    if (!config.anthropicApiKey.trim()) {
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

        if (config.typesafeApiKey.trim()) {
          await setRunStep(stats, 62, `Handshake: evaluating @${candidate.authorHandle} with Jev...`);
          const jev = await evaluatePostWithJev(config.typesafeApiKey, candidate, config.niches);
          summary = `${summary} · ${jev.summary}`;
          if (jev.intent === 'off_topic' || (jev.intent !== 'networking' && !jev.relevant) || jev.noul < 0.35) {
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
    await chrome.tabs.update(tabId, { url: chosen.url });
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    await setRunStep(stats, 92, `Handshake: replying to @${chosen.authorHandle}...`);
    const postRes = await sendToTab<PostResult>(tabId, {
      type: 'POST_REPLY',
      tweetId: chosen.tweetId,
      replyText,
      typingSpeed: config.typingSpeed,
      dryRun: isDryRun,
    });

    if (!postRes.ok) {
      if (postRes.reason === 'challenge' || postRes.reason === 'rate_limited' || postRes.reason === 'logged_out') {
        await pauseForSafety(
          config,
          stats,
          postRes.reason === 'challenge' ? 'paused_challenge' : postRes.reason === 'rate_limited' ? 'paused_rate_limit' : 'paused_logged_out',
          postRes.message,
        );
        scheduledNext = true;
      }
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
      config.dailyPost.varyWithClaude && config.anthropicApiKey.trim()
        ? await generateDailyPostVariation(config, template)
        : template;

    await setRunStep(stats, 60, 'Opening X composer...');
    const tabId = await getOrCreateXTab(config, stats, 'https://x.com/compose/post');
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 85, isDryRun ? 'Simulating daily check-in post...' : 'Publishing daily check-in post...');
    const res = await sendToTab<PostResult>(tabId, {
      type: 'PUBLISH_POST',
      postText,
      typingSpeed: config.typingSpeed,
      dryRun: isDryRun,
    });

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
  if (cfg.engagement?.followerSyncEnabled && cfg.xHandle?.trim() && (await isOverdueOrMissing(FOLLOWER_SYNC_ALARM_NAME, st.nextFollowerSyncAt))) {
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

  if (!config.anthropicApiKey.trim()) {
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
      const postRes = await sendToTab<PostResult>(tabId, {
        type: 'PUBLISH_POST',
        postText: queued.postText,
        typingSpeed: config.typingSpeed,
        dryRun: false,
      });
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
    const postRes = await sendToTab<PostResult>(tabId, {
      type: 'PUBLISH_POST',
      postText: textToPost,
      typingSpeed: config.typingSpeed,
      dryRun: isDryRun,
    });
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

  if (!cfg.engagement?.followerSyncEnabled || !cfg.xHandle?.trim()) {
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
    if (!config.anthropicApiKey.trim()) {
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

    await setRunStep(stats, 78, `Opening @${chosen.authorHandle}'s comment...`);
    await chrome.tabs.update(tabId, { url: chosen.url });
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 90, isDryRun ? `Simulating reply to @${chosen.authorHandle}...` : `Replying back to @${chosen.authorHandle}...`);
    const postRes = await sendToTab<PostResult>(tabId, {
      type: 'POST_REPLY',
      tweetId: chosen.tweetId,
      replyText,
      typingSpeed: config.typingSpeed,
      dryRun: isDryRun,
    });

    if (!postRes.ok) {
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

    await setRunStep(stats, 35, 'Checking followers in Notifications...');
    const tabId = await getOrCreateXTab(config, stats, 'https://x.com/notifications');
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

  if (minF <= 0 && maxF <= 0) {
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
      await chrome.tabs.update(tabId, { url: `https://x.com/${cand.authorHandle}` });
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
  config.enabled = false;
  config.handshake.enabled = false;
  config.engagement.replyToMentionsEnabled = false;
  config.engagement.followBackEnabled = false;
  config.engagement.followerSyncEnabled = false;
  await saveConfig(config);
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
  if (isRunningCycle) return;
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
        return;
      }
    }

    if (!config.anthropicApiKey.trim()) {
      stats.status = 'error';
      stats.statusMessage = 'Missing Anthropic API key. Add it in Settings.';
      await saveStats(stats);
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
        return;
      }

      if (scanRes.tweets.length === 0) {
        lastSkipMessage = `No eligible posts found for "${target.label}".`;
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

        if (config.typesafeApiKey.trim()) {
          await setRunStep(stats, 65, `Evaluating @${candidate.authorHandle} post with Jev...`);
          const jev = await evaluatePostWithJev(config.typesafeApiKey, candidate, config.niches);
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
      if (config.enabled) await scheduleNextRun(config, stats);
      return;
    }

    const isDryRun = config.mode === 'dry_run';
    await setRunStep(stats, 82, `Opening @${chosen.authorHandle}'s post...`);
    await chrome.tabs.update(tabId, { url: chosen.url });
    await sleep(800);
    await waitForTabComplete(tabId);
    await sleep(2000);

    await setRunStep(
      stats,
      92,
      isDryRun ? `Simulating reply to @${chosen.authorHandle}...` : `Typing & sending reply to @${chosen.authorHandle}...`,
    );
    const postRes = await sendToTab<PostResult>(tabId, {
      type: 'POST_REPLY',
      tweetId: chosen.tweetId,
      replyText,
      typingSpeed: config.typingSpeed,
      dryRun: isDryRun,
    });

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

    const postRes = await sendToTab<PostResult>(tabId, {
      type: 'POST_REPLY',
      tweetId: item.tweetId,
      replyText: textToSend,
      typingSpeed: config.typingSpeed,
      dryRun: false,
    });

    if (!postRes.ok) {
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
    return { ok: false, message: err instanceof Error ? err.message : String(err) };
  }
}
