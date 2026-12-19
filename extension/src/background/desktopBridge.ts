import { getConfig, getStoredStats } from '../shared/storage';
import { CHECKIN_STATUS_KEY, type CheckInStatus } from '../shared/checkInCard';
import { navigateAutomationTab, publishApprovedXPost } from './orchestrator';
import type {
  BookmarkPayload,
  BookmarkSyncResult,
  ContentMessage,
  DesktopBridgeStatus,
  DesktopJob,
  PostResult,
  ScanResult,
} from '../shared/types';

export const DESKTOP_BRIDGE_URL = 'http://127.0.0.1:4789';
export const DESKTOP_POLL_ALARM_NAME = 'xrep_desktop_poll';
const DESKTOP_STATUS_KEY = 'xrep_desktop_status';

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export async function getDesktopBridgeStatus(): Promise<DesktopBridgeStatus> {
  const res = await chrome.storage.local.get(DESKTOP_STATUS_KEY);
  const raw = res[DESKTOP_STATUS_KEY] as Partial<DesktopBridgeStatus> | undefined;
  return {
    connected: Boolean(raw?.connected),
    lastPollAt: raw?.lastPollAt,
    currentJob: raw?.currentJob,
    recentExecutions: raw?.recentExecutions ?? [],
  };
}

async function saveDesktopBridgeStatus(status: DesktopBridgeStatus): Promise<void> {
  await chrome.storage.local.set({ [DESKTOP_STATUS_KEY]: status });
}

/**
 * The tab for a job from the Mac app: XRep's own tab when it has one, else a new tab in XRep's own
 * window, else a new background tab. It used to take the first x.com tab found, which could be the
 * owner's, and navigate their page away (Dec 17 2026).
 */
/** Polls (400 ms each) to wait for the tab to reach the new path before accepting another page. */
const OLD_PAGE_GRACE_POLLS = 5;

function pathOf(url: string): string {
  try {
    return new URL(url).pathname.replace(/\/+$/, '');
  } catch {
    return '';
  }
}

export async function openOrUpdateTargetTab(url: string): Promise<number> {
  const stats = await getStoredStats().catch(() => undefined);
  let tabId: number | undefined;
  if (stats?.managedTabId !== undefined) {
    const tab = await chrome.tabs.get(stats.managedTabId).catch(() => undefined);
    const inOwnWindow = !chrome.windows || tab?.windowId === stats.managedWindowId;
    if (tab?.id !== undefined && inOwnWindow) {
      await navigateAutomationTab(tab.id, url);
      tabId = tab.id;
    }
  }
  if (tabId === undefined) {
    const inXRepWindow = stats?.managedWindowId !== undefined
      ? await chrome.windows?.get(stats.managedWindowId).then(() => true).catch(() => false)
      : false;
    const created = await chrome.tabs.create(
      inXRepWindow ? { url, active: true, windowId: stats!.managedWindowId } : { url, active: false },
    );
    if (!created.id) throw new Error(`Failed to open tab for ${url}`);
    tabId = created.id;
  }

  // Right after an update the tab can still report the old page as complete; wait for the new path
  // (a few polls, in case the site redirects elsewhere).
  const wantPath = pathOf(url);
  for (let i = 0; i < 20; i++) {
    const tab = await chrome.tabs.get(tabId);
    const onTarget = !wantPath || pathOf(tab.url ?? tab.pendingUrl ?? '') === wantPath;
    if (tab.status === 'complete' && (onTarget || i >= OLD_PAGE_GRACE_POLLS)) break;
    await sleep(400);
  }
  await sleep(1800);
  return tabId;
}

let lastStatsSent = '';

/** For tests: forget what was last reported. */
export function resetStatsReportForTests(): void {
  lastStatsSent = '';
}

/**
 * Reports today's running counts (replies, mention replies, follow-backs, handshakes, product posts)
 * to the Mac app, which keeps a daily history for the dashboard. Local only: nothing is read from X.
 * Sent only when a count changed.
 */
export async function sendStatsToMac(fetchFn: typeof fetch = fetch): Promise<boolean> {
  const stats = await getStoredStats();
  if (!stats?.date) return false;
  const body = JSON.stringify({
    date: stats.date,
    repliesSent: stats.repliesSent ?? 0,
    mentionRepliesSent: stats.mentionRepliesSent ?? 0,
    followBacksSent: stats.followBacksSent ?? 0,
    handshakesSent: stats.handshakesSent ?? 0,
    productPostsSent: stats.productPostsSent ?? 0,
  });
  if (body === lastStatsSent) return false;
  try {
    const res = await fetchFn(`${DESKTOP_BRIDGE_URL}/stats`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body,
    });
    if (!res.ok) return false;
    lastStatsSent = body;
    return true;
  } catch {
    return false;
  }
}

async function sendResultToMac(
  job: DesktopJob,
  ok: boolean,
  message: string,
  fetchFn: typeof fetch,
  data?: unknown,
  reason?: string,
): Promise<void> {
  // The controller counts rate_limited and challenge as strikes and pauses dispatch; it ignores the rest.
  await fetchFn(`${DESKTOP_BRIDGE_URL}/jobs/${encodeURIComponent(job.id)}/result`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ ok, message, data, reason }),
  }).catch(() => {});

  if (!ok) {
    await fetchFn(`${DESKTOP_BRIDGE_URL}/telemetry`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        level: 'ERROR',
        source: job.accountLabel || job.platform,
        message: `${job.action} failed: ${message}`,
      }),
    }).catch(() => {});
  }
}

/** Saves the Mac's check-in status for the popup card. A failure keeps the last copy. */
export async function saveCheckInStatus(fetchFn: typeof fetch = fetch): Promise<void> {
  try {
    const res = await fetchFn(`${DESKTOP_BRIDGE_URL}/checkin`);
    if (!res.ok) return;
    const status = (await res.json()) as CheckInStatus;
    await chrome.storage.local.set({ [CHECKIN_STATUS_KEY]: status });
  } catch {
    // An older Mac app has no /checkin; the card then stays as it was.
  }
}

/** Sends captured bookmarks to the Mac app for deduplication and Claude enrichment. */
export async function ingestBookmarksToMac(
  items: BookmarkPayload[],
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; added: number; total: number }> {
  if (items.length === 0) return { ok: true, added: 0, total: 0 };
  try {
    const res = await fetchFn(`${DESKTOP_BRIDGE_URL}/bookmarks/ingest`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ items }),
    });
    if (!res.ok) return { ok: false, added: 0, total: 0 };
    const data = (await res.json()) as { ok?: boolean; added?: number; total?: number };
    return { ok: Boolean(data.ok), added: data.added ?? 0, total: data.total ?? 0 };
  } catch {
    return { ok: false, added: 0, total: 0 };
  }
}

export async function fetchKnownBookmarkIds(
  platform: 'x' | 'linkedin',
  fetchFn: typeof fetch = fetch,
): Promise<string[]> {
  try {
    const res = await fetchFn(`${DESKTOP_BRIDGE_URL}/bookmarks/status?platform=${encodeURIComponent(platform)}`);
    if (!res.ok) return [];
    const data = (await res.json()) as { knownIds?: string[] };
    return Array.isArray(data.knownIds) ? data.knownIds : [];
  } catch {
    return [];
  }
}

function hostOf(url: string): string {
  try {
    return new URL(url).hostname.replace(/^www\./, '').toLowerCase();
  } catch {
    return '';
  }
}

/**
 * Opens a dedicated background tab for bookmark sync so an active X/LinkedIn cycle on
 * `managedTabId` cannot navigate the page away mid-scroll and close the message channel.
 */
async function openDedicatedBookmarkTab(url: string): Promise<number> {
  const stats = await getStoredStats().catch(() => undefined);
  const inXRepWindow = stats?.managedWindowId !== undefined
    ? await chrome.windows?.get(stats.managedWindowId).then(() => true).catch(() => false)
    : false;
  const created = await chrome.tabs.create(
    inXRepWindow ? { url, active: false, windowId: stats!.managedWindowId } : { url, active: false },
  );
  if (!created.id) throw new Error(`Failed to open tab for ${url}`);
  const tabId = created.id;

  const wantHost = hostOf(url);
  const wantPath = pathOf(url);
  for (let i = 0; i < 25; i++) {
    const tab = await chrome.tabs.get(tabId);
    const currentUrl = tab.url ?? tab.pendingUrl ?? '';
    const hostOk = !wantHost || hostOf(currentUrl) === wantHost;
    const pathOk = !wantPath || pathOf(currentUrl) === wantPath;
    if (tab.status === 'complete' && hostOk && (pathOk || i >= OLD_PAGE_GRACE_POLLS)) break;
    await sleep(400);
  }
  await sleep(1800);
  return tabId;
}

async function sendBookmarkSyncMessage(tabId: number, msg: ContentMessage): Promise<BookmarkSyncResult> {
  let lastErr: unknown;
  for (let attempt = 0; attempt < 4; attempt++) {
    try {
      return (await chrome.tabs.sendMessage(tabId, msg)) as BookmarkSyncResult;
    } catch (err) {
      lastErr = err;
      const text = err instanceof Error ? err.message : String(err);
      if (!/receiving end does not exist|could not establish connection/i.test(text) || attempt === 3) {
        throw err;
      }
      await sleep(700);
    }
  }
  throw lastErr;
}

export async function runBookmarkSyncForPlatform(
  platform: 'x' | 'linkedin',
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; added: number; message: string; reason?: string }> {
  const targetUrl =
    // X moved Bookmarks into History (x.com/i/bookmarks redirects there), Dec 2026.
    platform === 'x' ? 'https://x.com/i/history' : 'https://www.linkedin.com/my-items/saved-posts/';
  const keepAlive = setInterval(() => {
    void chrome.runtime?.getPlatformInfo?.().catch?.(() => {});
  }, 20_000);
  let tabId: number | undefined;
  try {
    tabId = await openDedicatedBookmarkTab(targetUrl);
    const knownIds = await fetchKnownBookmarkIds(platform, fetchFn);
    const res = await sendBookmarkSyncMessage(tabId, {
      type: 'SYNC_BOOKMARKS',
      platform,
      knownIds,
      maxItems: 200,
    });

    if (!res.ok) {
      return { ok: false, added: 0, message: res.message, reason: res.reason };
    }
    const ingest = await ingestBookmarksToMac(res.items, fetchFn);
    if (!ingest.ok) {
      return { ok: false, added: 0, message: 'XRep Studio is not reachable to save bookmarks.' };
    }
    return {
      ok: true,
      added: ingest.added,
      message:
        `Synced ${ingest.added} new ${platform === 'x' ? 'X' : 'LinkedIn'} bookmark(s) (${res.items.length} scanned).` +
        (res.note ? ` Found ${res.note}.` : ''),
    };
  } finally {
    clearInterval(keepAlive);
    if (tabId !== undefined) {
      await chrome.tabs.remove?.(tabId)?.catch?.(() => {});
    }
  }
}

export async function pollDesktopBridge(fetchFn: typeof fetch = fetch): Promise<DesktopBridgeStatus> {
  const status = await getDesktopBridgeStatus();
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 2500);

  let jobs: DesktopJob[] = [];
  try {
    const res = await fetchFn(`${DESKTOP_BRIDGE_URL}/jobs/pending`, { signal: controller.signal });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const data = (await res.json()) as { jobs?: DesktopJob[] };
    jobs = Array.isArray(data.jobs) ? data.jobs : [];
    status.connected = true;
    status.lastPollAt = Date.now();
  } catch {
    status.connected = false;
    status.currentJob = undefined;
    await saveDesktopBridgeStatus(status);
    return status;
  } finally {
    clearTimeout(timer);
  }

  await sendStatsToMac(fetchFn);
  await saveCheckInStatus(fetchFn);

  if (jobs.length === 0) {
    status.currentJob = undefined;
    await saveDesktopBridgeStatus(status);
    return status;
  }

  // Mode, discovery source and filters come only from the Mac app's settings file. An older
  // /config sync here overwrote them on every run, which reset the owner's choices.
  const config = await getConfig();

  for (const job of jobs) {
    status.currentJob = `${job.accountLabel} · ${job.action}`;
    await saveDesktopBridgeStatus(status);

    let ok = false;
    let message = 'Unknown error';
    let resultData: unknown;
    let failReason: string | undefined;
    try {
      if (job.action === 'SYNC_BOOKMARKS') {
        const syncRes = await runBookmarkSyncForPlatform(job.platform, fetchFn);
        ok = syncRes.ok;
        failReason = syncRes.reason;
        message = syncRes.message;
      } else if (job.platform === 'linkedin') {
        const targetUrl = job.targetUrl?.trim() || 'https://www.linkedin.com/feed/';
        const tabId = await openOrUpdateTargetTab(targetUrl);
        if (job.action === 'PUBLISH_POST') {
          const res = (await chrome.tabs.sendMessage(tabId, {
            type: 'LI_PUBLISH_POST',
            postText: job.text,
            dryRun: job.dryRun,
          } satisfies ContentMessage)) as PostResult;
          ok = res.ok;
          failReason = res.ok ? undefined : res.reason;
          message = res.ok ? (job.dryRun ? 'Dry-run LinkedIn post simulated' : 'Posted on LinkedIn') : res.message;
        } else if (job.action === 'PUBLISH_REPLY') {
          const res = (await chrome.tabs.sendMessage(tabId, {
            type: 'LI_PUBLISH_COMMENT',
            commentText: job.text,
            dryRun: job.dryRun,
          } satisfies ContentMessage)) as PostResult;
          ok = res.ok;
          failReason = res.ok ? undefined : res.reason;
          message = res.ok ? 'Commented on LinkedIn' : res.message;
        } else if (job.action === 'SCAN_FEED') {
          const res = (await chrome.tabs.sendMessage(tabId, {
            type: 'LI_SCAN_FEED',
          } satisfies ContentMessage)) as ScanResult;
          ok = res.ok;
          failReason = res.ok ? undefined : res.reason;
          message = res.ok ? `Scanned ${res.tweets.length} LinkedIn posts` : res.message;
        }
      } else {
        const targetUrl =
          job.targetUrl?.trim() ||
          (job.action === 'SCAN_FEED' ? 'https://x.com/home' : 'https://x.com/compose/post');
        if (job.action === 'PUBLISH_POST') {
          // Approved posts go out from XRep's background window, never from the owner's own x.com tab.
          const res = await publishApprovedXPost(job.text, job.dryRun);
          ok = res.ok;
          failReason = res.ok ? undefined : res.reason;
          message = res.ok ? (job.dryRun ? 'Dry-run X post simulated' : 'Posted on X') : res.message;
        } else if (job.action === 'PUBLISH_REPLY') {
          const tabId = await openOrUpdateTargetTab(targetUrl);
          const tweetIdMatch = targetUrl.match(/\/status\/(\d+)/);
          const tweetId = tweetIdMatch ? tweetIdMatch[1] : '';
          const res = (await chrome.tabs.sendMessage(tabId, {
            type: 'POST_REPLY',
            tweetId,
            replyText: job.text,
            typingSpeed: config.typingSpeed,
            dryRun: job.dryRun,
          } satisfies ContentMessage)) as PostResult;
          ok = res.ok;
          failReason = res.ok ? undefined : res.reason;
          message = res.ok ? (job.dryRun ? 'Dry-run X reply simulated' : 'Replied on X') : res.message;
        } else if (job.action === 'SCAN_FEED') {
          const tabId = await openOrUpdateTargetTab(targetUrl);
          const res = (await chrome.tabs.sendMessage(tabId, {
            type: 'SCAN_TWEETS',
            filters: config.filters,
            excludeTweetIds: [],
            cooldownHandles: [],
          } satisfies ContentMessage)) as ScanResult;
          ok = res.ok;
          failReason = res.ok ? undefined : res.reason;
          resultData = res.ok ? res.tweets : undefined;
          message = res.ok ? `Scanned ${res.tweets.length} X posts` : res.message;
        }
      }
    } catch (err) {
      ok = false;
      message = err instanceof Error ? err.message : String(err);
    }

    await sendResultToMac(job, ok, message, fetchFn, resultData, failReason);
    status.recentExecutions.unshift({
      id: job.id,
      timestamp: Date.now(),
      accountLabel: job.accountLabel || job.platform,
      action: job.action,
      ok,
      message,
    });
    status.recentExecutions = status.recentExecutions.slice(0, 5);
  }

  status.currentJob = undefined;
  await saveDesktopBridgeStatus(status);
  return status;
}

export async function ensureDesktopPollAlarm(): Promise<void> {
  const existing = await chrome.alarms.get?.(DESKTOP_POLL_ALARM_NAME);
  if (!existing) {
    await chrome.alarms.create(DESKTOP_POLL_ALARM_NAME, { periodInMinutes: 1 });
  }
}
