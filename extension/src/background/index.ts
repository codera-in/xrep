import {
  ensureTodayStats,
  getConfig,
  getLogs,
  getPostQueue,
  getQueue,
  getStudioState,
  randomIntInclusive,
  removeFromPostQueue,
  removeFromQueue,
  saveConfig,
  saveStats,
} from '../shared/storage';
import type { BackgroundMessage } from '../shared/types';
import { testApiKey } from './claudeClient';
import {
  DESKTOP_POLL_ALARM_NAME,
  ensureDesktopPollAlarm,
  getDesktopBridgeStatus,
  pollDesktopBridge,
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
    chrome.alarms.clear(DESKTOP_POLL_ALARM_NAME),
  ]);
}

chrome.runtime.onInstalled.addListener(async () => {
  chrome.sidePanel?.setPanelBehavior?.({ openPanelOnActionClick: true }).catch(() => {});
  const config = await getConfig();
  config.enabled = false;
  config.handshake.enabled = false;
  config.dailyPost.enabled = false;
  config.engagement.replyToMentionsEnabled = false;
  config.engagement.followBackEnabled = false;
  config.engagement.followerSyncEnabled = false;
  if (config.productPosts) config.productPosts.enabled = false;
  await saveConfig(config);
  await disableAllAutomatedAlarms();
});

chrome.runtime.onStartup?.addListener?.(async () => {
  await disableAllAutomatedAlarms();
});

chrome.alarms.onAlarm.addListener(async () => {
  // Safe Copilot Mode: all automated background alarm actions are disabled.
  await disableAllAutomatedAlarms();
});

chrome.runtime.onMessage.addListener((message: BackgroundMessage, _sender, sendResponse) => {
  (async () => {
    switch (message.type) {
      case 'GET_STATE': {
        const config = await getConfig();
        const stats = await ensureTodayStats(config);
        if (stats.status === 'running' && !isCycleRunning()) {
          stats.status = 'idle';
          stats.runProgress = undefined;
          stats.runStep = undefined;
          stats.statusMessage = 'Safe Copilot Mode (Manual Only)';
          await saveStats(stats);
        }
        await disableAllAutomatedAlarms();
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
        const config = await getConfig();
        config.enabled = false;
        await saveConfig(config);
        await disableAllAutomatedAlarms();
        sendResponse({ ok: true, message: 'Safe Copilot Mode: background automation stays off.' });
        break;
      }
      case 'RUN_NOW':
      case 'RUN_DAILY_POST_NOW':
      case 'RUN_MENTIONS_NOW':
      case 'RUN_FOLLOW_BACK_NOW':
      case 'RUN_HANDSHAKE_NOW':
      case 'RUN_FOLLOWER_SYNC_NOW':
      case 'POLL_DESKTOP_NOW': {
        sendResponse({
          ok: false,
          message: 'Safe Copilot Mode: automated browser actions are disabled. Use XRepMac Copy & Open.',
        });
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
        const config = await getConfig();
        config.enabled = false;
        await saveConfig(config);
        await disableAllAutomatedAlarms();
        sendResponse({ ok: true });
        break;
      }
      case 'TEST_API_KEY': {
        const res = await testApiKey(message.apiKey, message.model);
        sendResponse(res);
        break;
      }
      case 'TEST_JEV_KEY': {
        const res = await testJevApiKey(message.apiKey);
        sendResponse(res);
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
