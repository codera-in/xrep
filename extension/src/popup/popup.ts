import { executionDetail } from '../shared/executionLine';
import { clearLogs } from '../shared/storage';
import { CHECKIN_STATUS_KEY, checkInCardText, type CheckInStatus } from '../shared/checkInCard';
import type { DailyStats, DesktopBridgeStatus, ExtensionConfig, QueuedPost, QueuedReply, ReplyLogEntry } from '../shared/types';

interface StateResponse {
  config: ExtensionConfig;
  stats: DailyStats;
  logs: ReplyLogEntry[];
  queue: QueuedReply[];
  postQueue?: QueuedPost[];
  desktopStatus?: DesktopBridgeStatus;
}

const enabledToggle = document.getElementById('enabledToggle') as HTMLInputElement;
const enabledLabel = document.getElementById('enabledLabel') as HTMLSpanElement;
const modeBadge = document.getElementById('modeBadge') as HTMLSpanElement;
// Build stamp from the manifest, so it is clear whether Chrome is running the latest build.
const buildVersionEl = document.getElementById('buildVersion');
if (buildVersionEl && typeof chrome.runtime.getManifest === 'function') {
  const manifest = chrome.runtime.getManifest();
  buildVersionEl.textContent = manifest.version_name ?? manifest.version;
}
const alertBox = document.getElementById('alertBox') as HTMLDivElement;

const quotaText = document.getElementById('quotaText') as HTMLElement;
const progressBar = document.getElementById('progressBar') as HTMLDivElement;
const lastRunText = document.getElementById('lastRunText') as HTMLSpanElement;
const nextRunText = document.getElementById('nextRunText') as HTMLSpanElement;

const handshakeCountText = document.getElementById('handshakeCountText') as HTMLSpanElement;
const handshakeBar = document.getElementById('handshakeBar') as HTMLDivElement;
const lastHandshakeText = document.getElementById('lastHandshakeText') as HTMLSpanElement;
const nextHandshakeText = document.getElementById('nextHandshakeText') as HTMLSpanElement;

const checkInCadenceText = document.getElementById('checkInCadenceText') as HTMLSpanElement;
const lastCheckInText = document.getElementById('lastCheckInText') as HTMLSpanElement;
const nextCheckInText = document.getElementById('nextCheckInText') as HTMLSpanElement;

const mentionsCountText = document.getElementById('mentionsCountText') as HTMLSpanElement;
const lastMentionText = document.getElementById('lastMentionText') as HTMLDivElement;
const mentionsStatusText = document.getElementById('mentionsStatusText') as HTMLDivElement;

const followBackCountText = document.getElementById('followBackCountText') as HTMLSpanElement;
const lastFollowBackText = document.getElementById('lastFollowBackText') as HTMLDivElement;
const followBackStatusText = document.getElementById('followBackStatusText') as HTMLDivElement;
const desktopBridgeBadge = document.getElementById('desktopBridgeBadge') as HTMLSpanElement | null;
const desktopBridgeExecs = document.getElementById('desktopBridgeExecs') as HTMLDivElement | null;
const pollDesktopBtn = document.getElementById('pollDesktopBtn') as HTMLButtonElement | null;
const syncBookmarksXBtn = document.getElementById('syncBookmarksXBtn') as HTMLButtonElement | null;
const syncBookmarksLiBtn = document.getElementById('syncBookmarksLiBtn') as HTMLButtonElement | null;
const bookmarkSyncResult = document.getElementById('bookmarkSyncResult');

const statusPill = document.getElementById('statusPill') as HTMLDivElement;
type RunNowTrack = 'replies' | 'handshake' | 'checkin' | 'mentions' | 'followBack';
const runButtons = Array.from(document.querySelectorAll<HTMLButtonElement>('[data-run-track]'));
/** The track whose Run now button was clicked, until its run finishes. */
let activeTrack: RunNowTrack | null = null;

/** Disables every Run now button while any track runs; the clicked one reads "Running…". */
function updateRunButtons(cycleRunning: boolean): void {
  for (const btn of runButtons) {
    const mine = btn.dataset.runTrack === activeTrack;
    btn.disabled = cycleRunning || activeTrack !== null;
    btn.textContent = mine ? 'Running…' : btn.dataset.label ?? 'Run now';
    btn.classList.toggle('busy', mine);
  }
}
/** The last reply from Run or Poll, shown in the status line until the popup closes. */
let lastActionMessage = '';
const openOptionsBtn = document.getElementById('openOptionsBtn') as HTMLButtonElement;
const queueCount = document.getElementById('queueCount') as HTMLSpanElement;
const liveProgressCard = document.getElementById('liveProgressCard') as HTMLDivElement;
const liveStepText = document.getElementById('liveStepText') as HTMLSpanElement;
const livePercentText = document.getElementById('livePercentText') as HTMLSpanElement;
const liveProgressBar = document.getElementById('liveProgressBar') as HTMLDivElement;
const logList = document.getElementById('logList') as HTMLDivElement;
const logCount = document.getElementById('logCount') as HTMLSpanElement;
const clearActivityBtn = document.getElementById('clearActivityBtn') as HTMLButtonElement;

/**
 * When the Mac app posts the check-in through Zernio, the card shows the Mac's times, a "via Zernio"
 * tag and a link to the last one, and hides Run now (it would post a second check-in from Chrome).
 */
async function showZernioCheckIn(): Promise<void> {
  const stored = await chrome.storage?.local?.get?.(CHECKIN_STATUS_KEY).catch(() => ({}));
  const card = checkInCardText((stored as Record<string, CheckInStatus> | undefined)?.[CHECKIN_STATUS_KEY]);
  const runBtn = document.querySelector<HTMLButtonElement>('button[data-run-track="checkin"]');
  const viaTag = document.getElementById('checkInViaText');
  if (!card) {
    if (runBtn) runBtn.hidden = false;
    if (viaTag) viaTag.hidden = true;
    return;
  }
  if (runBtn) runBtn.hidden = true;
  if (viaTag) viaTag.hidden = false;
  lastCheckInText.textContent = card.last;
  if (card.lastUrl && /^https:\/\/(x|twitter)\.com\//.test(card.lastUrl)) {
    const link = document.createElement('a');
    link.href = card.lastUrl;
    link.target = '_blank';
    link.rel = 'noopener';
    link.textContent = ' ↗';
    link.title = 'Open the last check-in on X';
    lastCheckInText.append(link);
  }
  nextCheckInText.textContent = card.next;
}

function formatLastTime(ts?: number): string {
  if (!ts) return 'Last: —';
  const d = new Date(ts);
  const today = new Date();
  const sameDay =
    d.getFullYear() === today.getFullYear() &&
    d.getMonth() === today.getMonth() &&
    d.getDate() === today.getDate();
  const timeStr = d.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  if (sameDay) return `Last: ${timeStr}`;
  const dayStr = d.toLocaleDateString([], { month: 'short', day: 'numeric' });
  return `Last: ${dayStr}, ${timeStr}`;
}

function formatNextRun(nextRunAt?: number): string {
  if (!nextRunAt) return 'Next: —';
  const diffMs = nextRunAt - Date.now();
  if (diffMs < -60_000) return 'Next: Rescheduling...';
  const timeStr = new Date(nextRunAt).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
  const diffMin = Math.max(0, Math.round(diffMs / 60000));
  if (diffMin < 1) return `Next: ${timeStr} (<1m)`;
  if (diffMin < 60) return `Next: ${timeStr} (${diffMin}m)`;
  const hrs = Math.floor(diffMin / 60);
  const mins = diffMin % 60;
  return `Next: ${timeStr} (${hrs}h ${mins}m)`;
}

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
}

function render(state: StateResponse): void {
  const { config, stats, logs, queue } = state;

  enabledToggle.checked = Boolean(config.enabled);
  enabledToggle.disabled = false;
  enabledLabel.textContent = 'Automation';

  const modeName = config.mode === 'dry_run' ? 'Dry Run' : config.mode === 'approval' ? 'Approval' : 'Live';
  modeBadge.textContent = config.enabled ? `${modeName} · on` : `${modeName} · off`;

  updateRunButtons(stats.status === 'running');
  if (stats.status === 'running') {
    alertBox.style.display = 'none';
    liveProgressCard.style.display = 'block';
    const pct = stats.runProgress ?? 10;
    liveStepText.textContent = stats.runStep || 'Running...';
    livePercentText.textContent = `${pct}%`;
    liveProgressBar.style.width = `${pct}%`;
  } else {
    liveProgressCard.style.display = 'none';
    if (!config.anthropicKeySaved) {
      alertBox.style.display = 'block';
      alertBox.textContent = 'Add your Anthropic Claude API key in Settings to get started.';
    } else if (
      stats.status === 'paused_challenge' ||
      stats.status === 'paused_rate_limit' ||
      stats.status === 'paused_logged_out' ||
      stats.status === 'error'
    ) {
      alertBox.style.display = 'block';
      alertBox.textContent = stats.statusMessage || `Paused (${stats.status})`;
    } else {
      alertBox.style.display = 'none';
    }
  }

  // Track 1: Auto-Replies
  quotaText.textContent = `${stats.repliesSent} / ${stats.todayTarget}`;
  const pct = stats.todayTarget > 0 ? Math.min(100, Math.round((stats.repliesSent / stats.todayTarget) * 100)) : 0;
  progressBar.style.width = `${pct}%`;
  lastRunText.textContent = formatLastTime(stats.lastRunAt);
  nextRunText.textContent = config.enabled ? formatNextRun(stats.nextRunAt) : 'Paused';

  // Track 2: Handshake
  const hsTarget = config.handshake?.dailyTarget ?? 15;
  const hsSent = stats.handshakesSent ?? 0;
  handshakeCountText.textContent = `${hsSent} / ${hsTarget}`;
  const hsPct = hsTarget > 0 ? Math.min(100, Math.round((hsSent / hsTarget) * 100)) : 0;
  handshakeBar.style.width = `${hsPct}%`;
  lastHandshakeText.textContent = formatLastTime(stats.lastHandshakeAt);
  nextHandshakeText.textContent = config.handshake?.enabled ? formatNextRun(stats.nextHandshakeAt) : 'Off';

  // Track 3: Daily Check-In
  checkInCadenceText.textContent = config.dailyPost?.frequency === 'daily' ? 'Every day' : '4–5d / wk';
  lastCheckInText.textContent = formatLastTime(stats.lastDailyPostAt);
  if (config.dailyPost?.enabled && stats.nextDailyPostAt) {
    const dt = new Date(stats.nextDailyPostAt);
    nextCheckInText.textContent = `Next: ${dt.toLocaleDateString([], { weekday: 'short' })} ${dt.toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}`;
  } else {
    nextCheckInText.textContent = config.dailyPost?.enabled ? 'Next: Pending' : 'Off';
  }
  void showZernioCheckIn();

  // Track 4 & 5: Mentions & Follow-Back
  mentionsCountText.textContent = `${stats.mentionRepliesSent ?? 0}/${config.engagement?.maxMentionRepliesPerDay ?? 20}`;
  lastMentionText.textContent = formatLastTime(stats.lastMentionAt);
  mentionsStatusText.textContent = config.engagement?.replyToMentionsEnabled
    ? formatNextRun(stats.nextMentionAt)
    : 'Off';

  followBackCountText.textContent = `${stats.followBacksSent ?? 0}/${config.engagement?.maxFollowBacksPerDay ?? 12}`;
  lastFollowBackText.textContent = formatLastTime(stats.lastFollowBackAt);
  followBackStatusText.textContent = config.engagement?.followBackEnabled
    ? formatNextRun(stats.nextFollowBackAt)
    : 'Off';

  // Show the run's own reply and the real status together, so a result such as "No eligible posts" is visible.
  const realStatus = `Status: ${stats.status === 'running' ? stats.runStep || 'Running...' : stats.statusMessage || 'Idle'}`;
  statusPill.textContent = lastActionMessage ? `${lastActionMessage} · ${realStatus}` : realStatus;
  const totalQueued = queue.length + (state.postQueue?.length ?? 0);
  queueCount.textContent = totalQueued > 0 ? `(${totalQueued})` : '';

  if (desktopBridgeBadge && desktopBridgeExecs && state.desktopStatus) {
    const ds = state.desktopStatus;
    desktopBridgeBadge.textContent = ds.connected ? 'Connected ✓' : 'Offline (Standalone)';
    desktopBridgeBadge.style.color = ds.connected ? 'var(--green)' : 'var(--muted)';
    if (ds.currentJob) {
      desktopBridgeExecs.textContent = `Executing: ${ds.currentJob}`;
    } else if (ds.recentExecutions.length > 0) {
      desktopBridgeExecs.innerHTML = ds.recentExecutions
        .slice(0, 3)
        .map(
          (e) =>
            `<div title="${escapeHtml(e.message ?? '')}">${escapeHtml(e.accountLabel)} · ${escapeHtml(e.action)} · <span style="color:${e.ok ? 'var(--green)' : 'var(--red)'}">${e.ok ? 'ok' : 'err'}</span> <span style="color:var(--muted)">${escapeHtml(executionDetail(e))}</span></div>`,
        )
        .join('');
    } else {
      desktopBridgeExecs.textContent = 'Polling 127.0.0.1:4789 every 1m';
    }
  }

  const recentActions = logs.filter((l) => l.outcome !== 'skipped');
  logCount.textContent = String(recentActions.length);

  if (recentActions.length === 0) {
    logList.innerHTML = '<div class="muted">No replies yet.</div>';
  } else {
    logList.innerHTML = recentActions
      .slice(0, 15)
      .map(
        (l) => {
          const sentAt = new Date(l.timestamp).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' });
          return `
      <a class="log-item" href="${escapeHtml(l.tweetUrl)}" target="_blank" rel="noopener noreferrer" style="display:block; text-decoration:none; color:inherit;">
        <div class="row">
          <span>@${escapeHtml(l.authorHandle)} · <span class="muted">${escapeHtml(l.niche)}</span></span>
          <span class="muted">${sentAt} · <span class="outcome ${l.outcome}">${l.outcome}</span></span>
        </div>
        <div class="muted" style="margin-top:2px;">${escapeHtml(l.replyText)}</div>
        ${l.outcome === 'failed' && l.error ? `<div style="margin-top:2px; color:#f87171; font-size:11px;">Why: ${escapeHtml(l.error)}</div>` : ''}
      </a>`;
        },
      )
      .join('');
  }
}

let pollTimer: number | undefined;

async function refresh(): Promise<void> {
  const state = (await chrome.runtime.sendMessage({ type: 'GET_STATE' })) as StateResponse;
  render(state);
  if (state.stats.status === 'running' && !pollTimer) {
    pollTimer = window.setInterval(() => {
      refresh().catch(() => {});
    }, 600);
  } else if (state.stats.status !== 'running' && pollTimer) {
    clearInterval(pollTimer);
    pollTimer = undefined;
  }
}

enabledToggle.addEventListener('change', async () => {
  await chrome.runtime.sendMessage({ type: 'SET_ENABLED', enabled: enabledToggle.checked });
  await refresh();
});

// One Run now button per track card. One track runs at a time; the others wait.
for (const btn of runButtons) {
  btn.addEventListener('click', async () => {
    const track = btn.dataset.runTrack as RunNowTrack;
    const resultEl = document.getElementById(`runResult-${track}`);
    activeTrack = track;
    updateRunButtons(false);
    if (resultEl) resultEl.textContent = '';
    if (!pollTimer) {
      pollTimer = window.setInterval(() => {
        refresh().catch(() => {});
      }, 600);
    }
    try {
      const reply = (await chrome.runtime.sendMessage({ type: 'RUN_TRACK_NOW', track })) as
        | { ok?: boolean; message?: string }
        | undefined;
      if (resultEl) {
        resultEl.textContent = reply?.message ?? 'No reply from XRep.';
        resultEl.classList.toggle('failed', reply?.ok === false);
      }
    } catch (err) {
      if (resultEl) {
        resultEl.textContent = err instanceof Error ? err.message : String(err);
        resultEl.classList.add('failed');
      }
    } finally {
      if (pollTimer) {
        clearInterval(pollTimer);
        pollTimer = undefined;
      }
      activeTrack = null;
      await refresh().catch(() => {});
    }
  });
}

openOptionsBtn.addEventListener('click', () => {
  chrome.runtime.openOptionsPage();
});

clearActivityBtn.addEventListener('click', async () => {
  await clearLogs();
  await refresh();
});

pollDesktopBtn?.addEventListener('click', async () => {
  if (!pollDesktopBtn) return;
  pollDesktopBtn.disabled = true;
  pollDesktopBtn.textContent = 'Polling...';
  try {
    await chrome.runtime.sendMessage({ type: 'POLL_DESKTOP_NOW' });
    await refresh();
  } finally {
    pollDesktopBtn.disabled = false;
    pollDesktopBtn.textContent = 'Poll Mac App Now';
  }
});

async function handleBookmarkSync(platform: 'x' | 'linkedin', btn: HTMLButtonElement | null, label: string): Promise<void> {
  if (!btn) return;
  btn.disabled = true;
  btn.textContent = 'Syncing...';
  if (bookmarkSyncResult) {
    bookmarkSyncResult.textContent = '';
    bookmarkSyncResult.classList.remove('failed');
  }
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'SYNC_BOOKMARKS_NOW', platform })) as {
      ok?: boolean;
      message?: string;
    };
    if (bookmarkSyncResult) {
      bookmarkSyncResult.textContent = res?.message || (res?.ok ? 'Synced.' : 'Sync failed.');
      bookmarkSyncResult.classList.toggle('failed', !res?.ok);
    }
  } catch (err) {
    if (bookmarkSyncResult) {
      bookmarkSyncResult.textContent = err instanceof Error ? err.message : String(err);
      bookmarkSyncResult.classList.add('failed');
    }
  } finally {
    btn.disabled = false;
    btn.textContent = label;
  }
}

syncBookmarksXBtn?.addEventListener('click', () => {
  void handleBookmarkSync('x', syncBookmarksXBtn, 'Sync X Bookmarks');
});

syncBookmarksLiBtn?.addEventListener('click', () => {
  void handleBookmarkSync('linkedin', syncBookmarksLiBtn, 'Sync LinkedIn Saved');
});

// Keep sidebar live when background tracks update storage
chrome.storage?.onChanged?.addListener?.(() => {
  refresh().catch(() => {});
});

refresh();
