import {
  ensureTodayStats,
  getConfig,
  getLogs,
  getPostQueue,
  getQueue,
  getRepliedTweetIds,
  getStudioState,
  randomIntInclusive,
  recordRepliedTweet,
  removeFromPostQueue,
  removeFromQueue,
  saveConfig,
  saveStats,
  updateConfig,
} from '../shared/storage';
import type { BackgroundMessage, DailyStats, ExtensionConfig } from '../shared/types';
import { testApiKey } from './claudeClient';
import { sendDebugLog } from './debugLog';
import { bridgeUrlFor, draftReplyForPage, fetchReplyBudget, recordTypedReply } from './replyDrafter';
import { runTrackNow } from './runNow';
import {
  DESKTOP_POLL_ALARM_NAME,
  ensureDesktopPollAlarm,
  getDesktopBridgeStatus,
  ingestBookmarksToMac,
  pollDesktopBridge,
  runBookmarkSyncForPlatform,
} from './desktopBridge';
import { testJevApiKey } from './jevClient';
import {
  ALARM_NAME,
  DAILY_POST_ALARM_NAME,
  FOLLOW_BACK_ALARM_NAME,
  FOLLOWER_SYNC_ALARM_NAME,
  HANDSHAKE_ALARM_NAME,
  MENTIONS_ALARM_NAME,
  PRODUCT_POST_ALARM_NAME,
  approveQueuedPost,
  approveQueuedReply,
  isAutomationTab,
  isCycleRunning,
  reconcileMissedAlarms,
  runCycle,
  runDailyPost,
  runFollowBackCycle,
  runFollowerSyncCycle,
  runHandshakeCycle,
  runMentionsCycle,
  runProductPostCycle,
  scanUrlForStudio,
  scheduleDailyPost,
  scheduleFollowBack,
  scheduleFollowerSync,
  scheduleHandshake,
  scheduleMentions,
  scheduleNextRun,
  scheduleProductPost,
} from './orchestrator';
import {
  expandHookToPost,
  runHookLab,
  runStudioAgentWithCandidates,
  testBridgeConnection,
} from './studio';

chrome.sidePanel?.setPanelBehavior?.({ openPanelOnActionClick: true }).catch(() => {});

async function disableAllAutomatedAlarms(): Promise<void> {
  await Promise.all([
    chrome.alarms.clear(ALARM_NAME),
    chrome.alarms.clear(DAILY_POST_ALARM_NAME),
    chrome.alarms.clear(HANDSHAKE_ALARM_NAME),
    chrome.alarms.clear(MENTIONS_ALARM_NAME),
    chrome.alarms.clear(FOLLOW_BACK_ALARM_NAME),
    chrome.alarms.clear(FOLLOWER_SYNC_ALARM_NAME),
    chrome.alarms.clear(PRODUCT_POST_ALARM_NAME),
  ]);
}

// The desktop poll collects posts the owner approved in XRep Studio. It is not automation, so it runs
// whatever the automation toggle says (the Mac app still holds jobs back during a cooldown). Nothing
// created this alarm before, so approved posts stayed "pending" forever.
void ensureDesktopPollAlarm().catch(() => undefined);

/** Automation runs when the toggle is on. The mode decides whether it posts (Auto-Post) or only simulates (Dry Run). */
function automationAllowed(config: { enabled: boolean; mode: string }): boolean {
  return config.enabled;
}

async function resumeAutomation(): Promise<void> {
  const config = await getConfig();
  if (automationAllowed(config)) {
    // Each scheduler checks its own track switch and clears its alarm when that track is off.
    await scheduleNextRun(config);
    await scheduleHandshake(config);
    await scheduleDailyPost(config);
    await scheduleMentions(config);
    await scheduleFollowBack(config);
    await scheduleProductPost(config);
  } else {
    await disableAllAutomatedAlarms();
  }
}

/**
 * The tracks and their switches. A track turned on in the Mac app while automation is already on
 * gets no alarm until something schedules it, so GET_STATE schedules any that are missing.
 */
const TRACKS: Array<{
  alarm: string;
  statKey: 'nextRunAt' | 'nextHandshakeAt' | 'nextDailyPostAt' | 'nextMentionAt' | 'nextFollowBackAt' | 'nextProductPostAt';
  on: (c: ExtensionConfig) => boolean;
  schedule: (c: ExtensionConfig) => Promise<void>;
}> = [
  { alarm: ALARM_NAME, statKey: 'nextRunAt', on: () => true, schedule: scheduleNextRun },
  { alarm: HANDSHAKE_ALARM_NAME, statKey: 'nextHandshakeAt', on: (c) => Boolean(c.handshake?.enabled), schedule: scheduleHandshake },
  { alarm: DAILY_POST_ALARM_NAME, statKey: 'nextDailyPostAt', on: (c) => Boolean(c.dailyPost?.enabled), schedule: scheduleDailyPost },
  { alarm: MENTIONS_ALARM_NAME, statKey: 'nextMentionAt', on: (c) => Boolean(c.engagement?.replyToMentionsEnabled), schedule: scheduleMentions },
  { alarm: FOLLOW_BACK_ALARM_NAME, statKey: 'nextFollowBackAt', on: (c) => Boolean(c.engagement?.followBackEnabled), schedule: scheduleFollowBack },
  { alarm: PRODUCT_POST_ALARM_NAME, statKey: 'nextProductPostAt', on: (c) => Boolean(c.productPosts?.enabled), schedule: scheduleProductPost },
];

async function scheduleMissingTracks(config: ExtensionConfig): Promise<void> {
  // A running cycle reschedules its own track when it ends; leave scheduling to it meanwhile.
  if (isCycleRunning()) return;
  const alarms = new Set((await chrome.alarms.getAll()).map((a) => a.name));
  for (const t of TRACKS) {
    if (t.on(config) && !alarms.has(t.alarm)) await t.schedule(config);
  }
}

/**
 * The popup's "Next" times come from Chrome's alarms, not the saved stats: a long cycle saves its
 * own copy of the stats at every step and used to erase the times the schedulers wrote meanwhile.
 */
async function fillNextTimesFromAlarms(stats: DailyStats): Promise<void> {
  const byName = new Map((await chrome.alarms.getAll()).map((a) => [a.name, a.scheduledTime]));
  for (const t of TRACKS) {
    const when = byName.get(t.alarm);
    if (when !== undefined) stats[t.statKey] = when;
  }
}

/** Runs the track whose alarm fired. Follower sync (profile scraping) stays off. */
async function runAlarm(name: string): Promise<void> {
  switch (name) {
    case ALARM_NAME:
      await runCycle('alarm');
      break;
    case HANDSHAKE_ALARM_NAME:
      await runHandshakeCycle('alarm');
      break;
    case DAILY_POST_ALARM_NAME:
      await runDailyPost('alarm');
      break;
    case MENTIONS_ALARM_NAME:
      await runMentionsCycle('alarm');
      break;
    case FOLLOW_BACK_ALARM_NAME:
      await runFollowBackCycle('alarm');
      break;
    case PRODUCT_POST_ALARM_NAME:
      await runProductPostCycle('alarm');
      break;
    default:
      // The desktop poll alarm and anything unknown are not automation tracks.
      break;
  }
}

chrome.runtime.onInstalled.addListener(async () => {
  chrome.sidePanel?.setPanelBehavior?.({ openPanelOnActionClick: true }).catch(() => {});
  // Track switches (handshake, check-in, mentions, follow-back, product posts) come from the
  // Mac app's settings; the owner turned them on (Dec 14 2026). Follower sync stays off.
  // Do not save here. Saving sends this copy back to the Mac app, and a copy read while the app is
  // unreachable carries default values (for example mode "auto") that would overwrite the user's settings.
  await ensureDesktopPollAlarm();
  await resumeAutomation();
});

chrome.runtime.onStartup?.addListener?.(async () => {
  await ensureDesktopPollAlarm();
  await resumeAutomation();
});

chrome.alarms.onAlarm.addListener(async (alarm) => {
  if (alarm.name === DESKTOP_POLL_ALARM_NAME) {
    // Fires every minute; it used to start the reply cycle instead of polling the Mac app.
    await pollDesktopBridge().catch(() => undefined);
    return;
  }
  const config = await getConfig();
  if (!automationAllowed(config)) {
    await disableAllAutomatedAlarms();
    return;
  }
  await runAlarm(alarm.name);
});

chrome.runtime.onMessage.addListener((message: BackgroundMessage, sender, sendResponse) => {
  (async () => {
    switch (message.type) {
      case 'GET_STATE': {
        const config = await getConfig();
        const stats = await ensureTodayStats(config);
        if (stats.status === 'running' && !isCycleRunning()) {
          stats.status = 'idle';
          stats.runProgress = undefined;
          stats.runStep = undefined;
          // A run was cut off (extension reloaded or the worker stopped); the next one is scheduled.
          stats.statusMessage = 'Idle: the last run was interrupted; the next one is scheduled.';
          await saveStats(stats);
        }
        if (!automationAllowed(config)) await disableAllAutomatedAlarms();
        else await scheduleMissingTracks(config);
        await ensureDesktopPollAlarm();
        await fillNextTimesFromAlarms(stats);
        const [logs, queue, postQueue, studioState, desktopStatus] = await Promise.all([
          getLogs(),
          getQueue(),
          getPostQueue(),
          getStudioState(),
          getDesktopBridgeStatus(),
        ]);
        sendResponse({ config, stats, logs, queue, postQueue, studioState, desktopStatus });
        break;
      }
      case 'SET_ENABLED': {
        const wantOn = Boolean(message.enabled);
        // Only the Automation switch changes; the track switches stay as set in the Mac app.
        const config = await updateConfig((c) => {
          c.enabled = wantOn;
        });
        await resumeAutomation();
        const live = config.mode === 'auto';
        sendResponse({ ok: true, message: wantOn ? (live ? 'Automation on: replies are posted.' : 'Automation on (Dry Run): nothing is posted.') : 'Automation off.' });
        break;
      }
      case 'POLL_DESKTOP_NOW': {
        // Read-only poll of the Mac app's job queue. Safe in every mode.
        const status = await pollDesktopBridge();
        sendResponse({ ok: status.connected, message: status.connected ? 'Connected to XRep Studio.' : 'XRep Studio is not reachable. Is the Mac app running?' });
        break;
      }
      case 'BOOKMARKS_CAPTURED': {
        const res = await ingestBookmarksToMac(message.items);
        sendResponse(res);
        break;
      }
      case 'SYNC_BOOKMARKS_NOW': {
        const res = await runBookmarkSyncForPlatform(message.platform);
        sendResponse(res);
        break;
      }
      case 'RUN_NOW': {
        // The mode decides whether the run posts (Auto-Post) or only simulates (Dry Run).
        const config = await getConfig();
        void runCycle('manual');
        sendResponse({
          ok: true,
          message: config.mode === 'dry_run'
            ? 'Dry run started. Results appear in the Debug Logs tab in XRep Studio.'
            : 'Run started. Replies may be posted to X.',
        });
        break;
      }
      case 'RUN_TRACK_NOW':
        sendResponse(await runTrackNow(message.track));
        break;
      case 'RUN_DAILY_POST_NOW':
        sendResponse(await runDailyPost('manual'));
        break;
      case 'RUN_MENTIONS_NOW':
        sendResponse(await runMentionsCycle('manual'));
        break;
      case 'RUN_FOLLOW_BACK_NOW':
        sendResponse(await runFollowBackCycle('manual'));
        break;
      case 'RUN_HANDSHAKE_NOW':
        sendResponse(await runHandshakeCycle('manual'));
        break;
      case 'RUN_FOLLOWER_SYNC_NOW': {
        // Follower sync scrapes follower lists; the owner did not turn it on.
        sendResponse({ ok: false, message: 'Follower sync is off (Safe Copilot).' });
        break;
      }
      case 'RUN_PRODUCT_POST_NOW': {
        const res = await runProductPostCycle('manual', message.slot, message.format);
        sendResponse(res);
        break;
      }
      case 'RUN_STUDIO_AGENT': {
        const res = await runStudioAgentWithCandidates(message.agentId, scanUrlForStudio);
        sendResponse(res);
        break;
      }
      case 'GENERATE_HOOKS': {
        const res = await runHookLab(message.idea, message.format, message.useBridge);
        sendResponse(res);
        break;
      }
      case 'EXPAND_HOOK_TO_POST': {
        const res = await expandHookToPost(message.hookText, message.format, message.idea);
        sendResponse(res);
        break;
      }
      case 'TEST_BRIDGE': {
        const res = await testBridgeConnection(message.bridgeUrl);
        sendResponse(res);
        break;
      }
      case 'CONFIG_UPDATED': {
        // Settings changed in the Mac app: re-read them and apply the automation state. Nothing is saved here.
        await resumeAutomation();
        sendResponse({ ok: true });
        break;
      }
      case 'TEST_API_KEY': {
        // Tests the key the Mac app has saved. The options page saves the settings first.
        const res = await testApiKey(await getConfig(), message.model);
        sendResponse(res);
        break;
      }
      case 'TEST_JEV_KEY': {
        const res = await testJevApiKey(bridgeUrlFor(await getConfig()));
        sendResponse(res);
        break;
      }
      case 'REPLY_BUDGET': {
        const config = await getConfig();
        const budget = await fetchReplyBudget(bridgeUrlFor(config));
        sendResponse({
          ok: Boolean(budget),
          accounts: budget?.accounts ?? [],
          paused: budget?.paused ?? false,
          pauseMessage: budget?.pauseMessage ?? '',
        });
        break;
      }
      case 'REPLY_DRAFT': {
        const res = await draftReplyForPage({
          platform: message.platform,
          accountId: message.accountId,
          postUrl: message.postUrl,
          postText: message.postText,
          authorName: message.authorName,
          existingText: message.existingText,
          profileLabel: message.profileLabel,
          profileKind: message.profileKind,
        });
        sendResponse(res);
        break;
      }
      case 'DEBUG_LOG': {
        await sendDebugLog(message.level, message.source, message.message);
        sendResponse({ ok: true });
        break;
      }
      case 'REPLY_TYPED': {
        // Sent by the drafter when the owner clicks Reply on a drafted box.
        const config = await getConfig();
        const res = await recordTypedReply(
          bridgeUrlFor(config),
          message.accountId,
          message.platform,
          message.postUrl,
          message.charCount,
        );
        // Remember the post, so neither the drafter nor Auto-Post replies to it again.
        const sent = message.platform === 'x' ? message.postUrl.match(/x\.com\/([^/]+)\/status\/(\d+)/) : null;
        if (sent) await recordRepliedTweet(sent[2], sent[1]);
        sendResponse(res);
        break;
      }
      case 'IS_AUTOMATION_TAB': {
        // Asked by the drafter in a tab: is automation driving this tab right now?
        sendResponse({ busy: isAutomationTab(sender.tab?.id) });
        break;
      }
      case 'REPLY_STATUS': {
        const id = message.postUrl.match(/\/status\/(\d+)/)?.[1] ?? '';
        const [config, repliedIds] = await Promise.all([getConfig(), getRepliedTweetIds()]);
        sendResponse({
          alreadyReplied: Boolean(id) && repliedIds.includes(id),
          ownHandle: (config.xHandle ?? '').trim().replace(/^@/, '').toLowerCase(),
        });
        break;
      }
      case 'APPROVE_QUEUED':
      case 'APPROVE_POST': {
        sendResponse({
          ok: false,
          message: 'Safe Copilot Mode: copy draft and post manually in X/LinkedIn.',
        });
        break;
      }
      case 'DISCARD_QUEUED': {
        await removeFromQueue(message.id);
        sendResponse({ ok: true });
        break;
      }
      case 'DISCARD_POST': {
        await removeFromPostQueue(message.id);
        sendResponse({ ok: true });
        break;
      }
    }
  })().catch((err) => {
    sendResponse({ ok: false, message: err instanceof Error ? err.message : String(err) });
  });
  return true;
});
