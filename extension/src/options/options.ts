import {
  clearLogs,
  ensureTodayStats,
  getConfig,
  getFollowerTrackerState,
  getLogs,
  getPostQueue,
  getQueue,
  getStudioState,
  getTriggerLogs,
  saveConfig,
} from '../shared/storage';
import type {
  DiscoverySource,
  ExtensionConfig,
  FollowerTrackerState,
  OperatingMode,
  PostFormat,
  QueuedPost,
  StudioAgentId,
  StudioState,
} from '../shared/types';

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;

// Tab switching
document.querySelectorAll<HTMLButtonElement>('.tab-btn').forEach((btn) => {
  btn.addEventListener('click', () => {
    document.querySelectorAll('.tab-btn').forEach((b) => b.classList.remove('active'));
    document.querySelectorAll('.panel').forEach((p) => p.classList.remove('active'));
    btn.classList.add('active');
    const tab = btn.dataset.tab!;
    $(`tab-${tab}`).classList.add('active');
    if (tab === 'queue' || tab === 'logs' || tab === 'studio') {
      refreshQueueAndLogs().catch(() => {});
    }
  });
});

function escapeHtml(s: string): string {
  return s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);
}

async function loadAll(): Promise<void> {
  const [config, queue, logs] = await Promise.all([getConfig(), getQueue(), getLogs()]);
  const stats = await ensureTodayStats(config);

  const nextReplyStr = config.enabled && stats.nextRunAt
    ? new Date(stats.nextRunAt).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })
    : config.enabled ? 'Pending' : 'Paused';
  const nextCheckInStr = config.dailyPost?.enabled && stats.nextDailyPostAt
    ? new Date(stats.nextDailyPostAt).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })
    : 'Disabled';
  const nextHandshakeStr = config.handshake?.enabled && stats.nextHandshakeAt
    ? new Date(stats.nextHandshakeAt).toLocaleString([], { weekday: 'short', hour: 'numeric', minute: '2-digit' })
    : config.handshake?.enabled ? 'Pending' : 'Disabled';
  const summaryEl = document.getElementById('scheduleSummary');
  if (summaryEl) {
    summaryEl.innerHTML =
      `<div><strong>Auto-Replies:</strong> ${config.enabled ? 'Active' : 'Paused'} · <strong>Next Run:</strong> ${escapeHtml(nextReplyStr)} · <strong>Today:</strong> ${stats.repliesSent} / ${stats.todayTarget}</div>` +
      `<div><strong>Handshake Track:</strong> ${escapeHtml(nextHandshakeStr)} · <strong>Today:</strong> ${stats.handshakesSent ?? 0} / ${config.handshake.dailyTarget} · <strong>Daily Check-In:</strong> ${escapeHtml(nextCheckInStr)}</div>` +
      `<div><strong>Mentions Today:</strong> ${stats.mentionRepliesSent} / ${config.engagement.maxMentionRepliesPerDay} · <strong>Follow-Backs Today:</strong> ${stats.followBacksSent} / ${config.engagement.maxFollowBacksPerDay}</div>`;
  }

  $<HTMLInputElement>('apiKey').value = config.anthropicApiKey;
  $<HTMLSelectElement>('claudeModel').value = config.claudeModel;
  $<HTMLInputElement>('typesafeApiKey').value = config.typesafeApiKey ?? '';
  $<HTMLSelectElement>('mode').value = config.mode;
  $<HTMLInputElement>('reuseBackgroundTab').checked = config.reuseBackgroundTab;
  $<HTMLInputElement>('dailyTargetMin').value = String(config.dailyTargetMin);
  $<HTMLInputElement>('dailyTargetMax').value = String(config.dailyTargetMax);
  $<HTMLInputElement>('activeHoursStart').value = String(config.activeHoursStart);
  $<HTMLInputElement>('activeHoursEnd').value = String(config.activeHoursEnd);
  $<HTMLInputElement>('minDelayMinutes').value = String(config.minDelayMinutes);
  $<HTMLInputElement>('maxDelayMinutes').value = String(config.maxDelayMinutes);
  $<HTMLInputElement>('typingMinMs').value = String(config.typingSpeed.minMs);
  $<HTMLInputElement>('typingMaxMs').value = String(config.typingSpeed.maxMs);
  $<HTMLInputElement>('dailyPostEnabled').checked = config.dailyPost.enabled;
  $<HTMLSelectElement>('dailyPostFrequency').value = config.dailyPost.frequency ?? '4_5_per_week';
  $<HTMLInputElement>('dailyPostStart').value = config.dailyPost.windowStart;
  $<HTMLInputElement>('dailyPostEnd').value = config.dailyPost.windowEnd;
  $<HTMLTextAreaElement>('dailyPostTemplate').value = config.dailyPost.template;
  $<HTMLInputElement>('dailyPostVary').checked = config.dailyPost.varyWithClaude;
  $<HTMLInputElement>('replyToMentionsEnabled').checked = config.engagement.replyToMentionsEnabled;
  $<HTMLInputElement>('maxMentionRepliesPerDay').value = String(config.engagement.maxMentionRepliesPerDay);
  $<HTMLInputElement>('followBackEnabled').checked = config.engagement.followBackEnabled;
  $<HTMLInputElement>('maxFollowBacksPerDay').value = String(config.engagement.maxFollowBacksPerDay);
  $<HTMLInputElement>('xHandle').value = config.xHandle ?? '';
  $<HTMLInputElement>('followerSyncEnabled').checked = config.engagement.followerSyncEnabled ?? false;
  $<HTMLSelectElement>('discoverySource').value = config.discoverySource ?? 'both';
  $<HTMLInputElement>('handshakeEnabled').checked = config.handshake.enabled;
  $<HTMLInputElement>('handshakeDailyTarget').value = String(config.handshake.dailyTarget);
  $<HTMLInputElement>('handshakeFollow').checked = config.handshake.followOnConnect;
  $<HTMLInputElement>('handshakeMinDelay').value = String(config.handshake.minDelayMinutes);
  $<HTMLInputElement>('handshakeMaxDelay').value = String(config.handshake.maxDelayMinutes);
  $<HTMLTextAreaElement>('handshakeQueries').value = config.handshake.queries.join('\n');

  $<HTMLTextAreaElement>('userBio').value = config.userBio;
  $<HTMLTextAreaElement>('niches').value = config.niches.join('\n');
  $<HTMLTextAreaElement>('communityUrls').value = config.communityUrls.join('\n');
  $<HTMLTextAreaElement>('personaPrompt').value = config.personaPrompt;
  $<HTMLInputElement>('minFollowers').value = String(config.filters.minFollowers ?? 200);
  $<HTMLInputElement>('maxFollowers').value = String(config.filters.maxFollowers ?? 25000);
  $<HTMLInputElement>('minLikes').value = String(config.filters.minLikes);
  $<HTMLInputElement>('maxAgeHours').value = String(config.filters.maxAgeHours);
  $<HTMLInputElement>('authorCooldownHours').value = String(config.filters.authorCooldownHours);
  $<HTMLInputElement>('blockedWords').value = config.filters.blockedWords.join(', ');
  $<HTMLInputElement>('skipReplies').checked = config.filters.skipReplies;

  const pp = config.productPosts;
  if ($('productPostsEnabled')) {
    $<HTMLInputElement>('productPostsEnabled').checked = pp?.enabled ?? false;
    $<HTMLSelectElement>('productPublishMode').value = pp?.publishMode ?? 'approval';
    $<HTMLInputElement>('bridgeUrl').value = pp?.bridgeUrl ?? 'http://127.0.0.1:4789';
    $<HTMLInputElement>('morningPostStart').value = pp?.morningStart ?? '09:30';
    $<HTMLInputElement>('morningPostEnd').value = pp?.morningEnd ?? '11:30';
    $<HTMLInputElement>('eveningPostStart').value = pp?.eveningStart ?? '19:00';
    $<HTMLInputElement>('eveningPostEnd').value = pp?.eveningEnd ?? '21:00';
    $<HTMLTextAreaElement>('productsText').value = pp?.productsText ?? '';
    $<HTMLTextAreaElement>('manualNotes').value = pp?.manualNotes ?? '';
  }

  const [triggerLogs, followerTracker, postQueue, studioState] = await Promise.all([
    getTriggerLogs(),
    getFollowerTrackerState(),
    getPostQueue(),
    getStudioState(),
  ]);
  $('queueTabCount').textContent = String(queue.length + postQueue.length);
  renderPostQueue(postQueue);
  renderQueue(queue);
  renderStudio(studioState);
  renderFollowerHistory(followerTracker);
  renderTriggerTelemetry(stats.triggerCounts ?? {}, triggerLogs);
  renderLogs(logs);
}

async function refreshQueueAndLogs(): Promise<void> {
  const [config, queue, postQueue, logs, triggerLogs, followerTracker, studioState] = await Promise.all([
    getConfig(),
    getQueue(),
    getPostQueue(),
    getLogs(),
    getTriggerLogs(),
    getFollowerTrackerState(),
    getStudioState(),
  ]);
  const stats = await ensureTodayStats(config);
  $('queueTabCount').textContent = String(queue.length + postQueue.length);
  renderPostQueue(postQueue);
  renderQueue(queue);
  renderStudio(studioState);
  renderFollowerHistory(followerTracker);
  renderTriggerTelemetry(stats.triggerCounts ?? {}, triggerLogs);
  renderLogs(logs);
}

function renderFollowerHistory(state: FollowerTrackerState): void {
  const sumEl = document.getElementById('followerSyncSummary');
  const listEl = document.getElementById('followerHistoryList');
  if (sumEl) {
    if (!state.lastSyncedAt) {
      sumEl.textContent = 'Set your X handle in Settings and click Sync Followers Now to start tracking.';
    } else {
      const syncedStr = new Date(state.lastSyncedAt).toLocaleString([], {
        month: 'short',
        day: 'numeric',
        hour: 'numeric',
        minute: '2-digit',
      });
      sumEl.innerHTML = `Last synced: <strong>${escapeHtml(syncedStr)}</strong> &middot; Tracked followers: <strong>${state.snapshot.length}</strong>`;
    }
  }
  if (!listEl) return;
  if (state.history.length === 0) {
    listEl.innerHTML = '<div class="muted">No follower snapshots recorded yet.</div>';
    return;
  }
  const formatHandleLinks = (handles: string[], color: string, prefix: string) =>
    handles
      .map(
        (h) =>
          `<a href="https://x.com/${encodeURIComponent(h)}" target="_blank" rel="noreferrer" style="color:${color}; text-decoration:none; margin-right:6px;">${prefix}@${escapeHtml(h)}</a>`,
      )
      .join(' ');

  listEl.innerHTML = state.history
    .map((entry) => {
      const partialNote = entry.complete ? '' : ' <span class="muted">(partial scan — unfollows skipped)</span>';
      const newHtml =
        entry.newFollowers.length > 0
          ? `<div style="margin-top:4px;"><span style="color:var(--green);">+${entry.newFollowers.length} New:</span> ${formatHandleLinks(entry.newFollowers, 'var(--green)', '')}</div>`
          : '';
      const unfollowHtml =
        entry.unfollowers.length > 0
          ? `<div style="margin-top:4px;"><span style="color:var(--red);">-${entry.unfollowers.length} Unfollowed:</span> ${formatHandleLinks(entry.unfollowers, 'var(--red)', '')}</div>`
          : '';
      const steadyHtml =
        entry.newFollowers.length === 0 && entry.unfollowers.length === 0
          ? `<div class="muted" style="margin-top:3px;">No changes recorded (${entry.totalCount} total).</div>`
          : '';
      return `<div style="padding:8px 0; border-bottom:1px solid #262930; font-size:12px;">
        <div><strong>${escapeHtml(entry.date)}</strong> &middot; ${entry.totalCount} followers${partialNote}</div>
        ${newHtml}${unfollowHtml}${steadyHtml}
      </div>`;
    })
    .join('');
}

function renderTriggerTelemetry(
  counts: Record<string, number | undefined>,
  triggerLogs: Awaited<ReturnType<typeof getTriggerLogs>>,
): void {
  const sumEl = document.getElementById('triggerSummary');
  const listEl = document.getElementById('triggerLogsList');
  if (sumEl) {
    sumEl.innerHTML =
      `<div><strong>Today's Triggers:</strong> Auto-Reply: ${counts.auto_reply ?? 0} · Handshake: ${counts.handshake ?? 0} · Daily Check-In: ${counts.daily_post ?? 0} · Mentions: ${counts.mentions ?? 0} · Follow-Back: ${counts.follow_back ?? 0}</div>`;
  }
  if (listEl) {
    if (triggerLogs.length === 0) {
      listEl.innerHTML = '<div class="muted">No trigger runs recorded yet.</div>';
    } else {
      listEl.innerHTML = triggerLogs
        .slice(0, 25)
        .map(
          (t) =>
            `<div style="border-top:1px solid var(--border); padding:4px 0;">${new Date(t.timestamp).toLocaleTimeString()} · <strong>${escapeHtml(t.track)}</strong> (${t.trigger}) · <strong>${t.outcome}</strong> · scanned=${t.candidatesScanned} skipped=${t.skippedCount} sent=${t.sentCount}${t.reason ? ` · ${escapeHtml(t.reason)}` : ''}</div>`,
        )
        .join('');
    }
  }
}

function renderPostQueue(postQueue: QueuedPost[]): void {
  const el = document.getElementById('postQueueList');
  if (!el) return;
  if (postQueue.length === 0) {
    el.innerHTML = '<div class="muted">No post drafts waiting for approval.</div>';
    return;
  }
  el.innerHTML = postQueue
    .map(
      (p) => `
    <div class="queue-item" data-post-id="${p.id}">
      <div style="display:flex; justify-content:space-between; align-items:center; gap:8px; margin-bottom:4px;">
        <strong>${escapeHtml(p.title)}</strong>
        <span class="muted" style="font-size:11px;">${escapeHtml(p.slot)} · ${escapeHtml(p.format)} · ${escapeHtml(p.driver)}</span>
      </div>
      <div class="muted" style="margin-bottom:6px; font-size:11px;">Source: ${escapeHtml(p.sourceSummary)}</div>
      <textarea class="post-edit" style="min-height:110px;">${escapeHtml(p.postText)}</textarea>
      <div class="muted char-count" style="font-size:11px; margin-top:4px;">${p.postText.length} chars</div>
      <div class="queue-actions">
        <button class="primary approve-post-btn">Post Now</button>
        <button class="danger discard-post-btn">Discard</button>
      </div>
    </div>`,
    )
    .join('');

  el.querySelectorAll<HTMLElement>('.queue-item').forEach((item) => {
    const id = item.dataset.postId!;
    const textarea = item.querySelector<HTMLTextAreaElement>('.post-edit')!;
    const countEl = item.querySelector<HTMLElement>('.char-count')!;
    textarea.addEventListener('input', () => {
      countEl.textContent = `${textarea.value.length} chars`;
    });
    item.querySelector('.approve-post-btn')?.addEventListener('click', async () => {
      const btn = item.querySelector<HTMLButtonElement>('.approve-post-btn')!;
      btn.disabled = true;
      btn.textContent = 'Posting...';
      await chrome.runtime.sendMessage({ type: 'APPROVE_POST', id, editedText: textarea.value });
      await refreshQueueAndLogs();
    });
    item.querySelector('.discard-post-btn')?.addEventListener('click', async () => {
      await chrome.runtime.sendMessage({ type: 'DISCARD_POST', id });
      await refreshQueueAndLogs();
    });
  });
}

const STUDIO_AGENTS: Array<{
  id: StudioAgentId;
  schedule: string;
  color: string;
  name: string;
  whatItSends: string;
  actionLine: string;
}> = [
  {
    id: 'researcher',
    schedule: 'MORNING',
    color: '#a1623b',
    name: 'Researcher',
    whatItSends: '5 posts that took off overnight, and why.',
    actionLine: 'I pick today\'s topic.',
  },
  {
    id: 'post_mortem',
    schedule: 'MORNING',
    color: '#10b981',
    name: 'Post-Mortem',
    whatItSends: 'Yesterday\'s posts next to my best ones.',
    actionLine: 'I fix one thing today.',
  },
  {
    id: 'news_radar',
    schedule: 'ALL DAY',
    color: '#f97316',
    name: 'News Radar',
    whatItSends: 'A ping with the source the moment my niche moves.',
    actionLine: 'I post while it\'s still news.',
  },
  {
    id: 'hook_lab',
    schedule: 'ON DEMAND',
    color: '#8b5cf6',
    name: 'Hook Lab',
    whatItSends: '10 hooks for any messy idea.',
    actionLine: 'I pick one and rewrite it.',
  },
  {
    id: 'reply_radar',
    schedule: 'LUNCH',
    color: '#3b82f6',
    name: 'Reply Radar',
    whatItSends: '10 fresh posts from accounts 2-10x my size.',
    actionLine: 'I reply in my own words.',
  },
  {
    id: 'analytics_coach',
    schedule: '22:00',
    color: '#71717a',
    name: 'Analytics Coach',
    whatItSends: 'Today\'s winners, flops and a plan for tomorrow.',
    actionLine: 'I plan tomorrow\'s posts.',
  },
];

function renderStudio(state: StudioState): void {
  const hookResultsEl = document.getElementById('hookResults');
  const hookReport = state.hook_lab;
  if (hookResultsEl && hookReport && hookReport.items.length > 0) {
    hookResultsEl.innerHTML = hookReport.items
      .map(
        (item, idx) => `
      <div style="display:flex; justify-content:space-between; align-items:flex-start; gap:10px; padding:8px 0; border-top:1px solid var(--border);">
        <div style="font-size:13px; flex:1;"><strong>#${idx + 1}</strong> ${escapeHtml(item.detail)}</div>
        <button class="expand-hook-btn" data-hook="${escapeHtml(item.hookText ?? item.detail)}" data-format="${item.format ?? 'breakdown'}" style="white-space:nowrap;">Draft Post →</button>
      </div>`,
      )
      .join('');

    hookResultsEl.querySelectorAll<HTMLButtonElement>('.expand-hook-btn').forEach((btn) => {
      btn.addEventListener('click', async () => {
        btn.disabled = true;
        btn.textContent = 'Drafting...';
        const idea = (document.getElementById('hookIdea') as HTMLTextAreaElement | null)?.value ?? '';
        await chrome.runtime.sendMessage({
          type: 'EXPAND_HOOK_TO_POST',
          hookText: btn.dataset.hook ?? '',
          format: (btn.dataset.format as PostFormat) || 'breakdown',
          idea,
        });
        await refreshQueueAndLogs();
        btn.textContent = 'Queued ✓';
      });
    });
  }

  const gridEl = document.getElementById('studioAgentsGrid');
  if (!gridEl) return;
  gridEl.innerHTML = STUDIO_AGENTS.map((agent) => {
    const report = state[agent.id];
    const updatedStr = report
      ? new Date(report.updatedAt).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })
      : 'Never run';
    const itemsHtml = report?.items?.length
      ? report.items
          .slice(0, 5)
          .map(
            (it) =>
              `<div style="padding:5px 0; border-top:1px solid var(--border); font-size:12px;">
                <div><strong>${escapeHtml(it.title)}</strong>${it.url ? ` · <a href="${it.url}" target="_blank" style="color:var(--accent)">Open</a>` : ''}</div>
                <div class="muted">${escapeHtml(it.detail)}</div>
              </div>`,
          )
          .join('')
      : '';
    return `
      <div class="card" style="margin-bottom:0;">
        <div style="display:flex; justify-content:space-between; align-items:center; margin-bottom:10px;">
          <span style="background:#0b0c0f; border:1px solid var(--border); padding:2px 8px; border-radius:999px; font-size:10px; font-weight:700; letter-spacing:0.06em;">${agent.schedule}</span>
          <span class="muted" style="font-size:11px;">${escapeHtml(updatedStr)}</span>
        </div>
        <div style="display:flex; align-items:center; gap:10px; margin-bottom:10px;">
          <span style="width:26px; height:26px; border-radius:999px; background:${agent.color}; display:inline-flex; align-items:center; justify-content:center; font-weight:700; color:#fff; font-size:12px;">“</span>
          <strong style="font-size:16px;">${agent.name}</strong>
        </div>
        <div class="muted" style="font-size:10px; text-transform:uppercase; letter-spacing:0.05em;">What it sends me</div>
        <div style="font-size:13px; margin:4px 0 10px;">${escapeHtml(agent.whatItSends)}</div>
        <div style="display:flex; justify-content:space-between; align-items:center; gap:8px; background:#0f1116; padding:6px 10px; border-radius:8px; margin-bottom:8px;">
          <span style="font-size:12px;">→ ${escapeHtml(agent.actionLine)}</span>
          <button class="run-studio-agent-btn" data-agent="${agent.id}" style="padding:4px 10px; font-size:12px;">Run</button>
        </div>
        ${report ? `<div style="font-size:12px; margin-bottom:6px;">${escapeHtml(report.summary)}</div>${itemsHtml}` : ''}
      </div>`;
  }).join('');

  gridEl.querySelectorAll<HTMLButtonElement>('.run-studio-agent-btn').forEach((btn) => {
    btn.addEventListener('click', async () => {
      btn.disabled = true;
      btn.textContent = 'Running...';
      await chrome.runtime.sendMessage({
        type: 'RUN_STUDIO_AGENT',
        agentId: btn.dataset.agent as StudioAgentId,
      });
      await refreshQueueAndLogs();
    });
  });
}

function renderQueue(queue: Awaited<ReturnType<typeof getQueue>>): void {
  const el = $('queueList');
  if (queue.length === 0) {
    el.innerHTML = '<div class="muted">No items waiting for approval.</div>';
    return;
  }
  el.innerHTML = queue
    .map(
      (q) => `
    <div class="queue-item" data-id="${q.id}">
      <div class="muted">@${escapeHtml(q.authorHandle)} · ${escapeHtml(q.niche)} · <a href="${q.tweetUrl}" target="_blank" style="color:var(--accent)">View Post</a></div>
      <div style="margin: 6px 0; font-size: 13px;">${escapeHtml(q.tweetText)}</div>
      <textarea class="queue-edit" style="min-height: 64px;">${escapeHtml(q.replyText)}</textarea>
      <div style="display:flex; gap:8px; margin-top:8px;">
        <button class="primary approve-btn" data-id="${q.id}">Send Reply</button>
        <button class="danger discard-btn" data-id="${q.id}">Discard</button>
      </div>
    </div>`,
    )
    .join('');

  el.querySelectorAll<HTMLButtonElement>('.approve-btn').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const id = btn.dataset.id!;
      const container = btn.closest('.queue-item')!;
      const editedText = (container.querySelector('.queue-edit') as HTMLTextAreaElement).value;
      btn.disabled = true;
      btn.textContent = 'Sending...';
      await chrome.runtime.sendMessage({ type: 'APPROVE_QUEUED', id, editedText });
      await loadAll();
    });
  });

  el.querySelectorAll<HTMLButtonElement>('.discard-btn').forEach((btn) => {
    btn.addEventListener('click', async () => {
      const id = btn.dataset.id!;
      await chrome.runtime.sendMessage({ type: 'DISCARD_QUEUED', id });
      await loadAll();
    });
  });
}

function renderLogs(logs: Awaited<ReturnType<typeof getLogs>>): void {
  const el = $('logsList');
  if (logs.length === 0) {
    el.innerHTML = '<div class="muted">No activity recorded yet.</div>';
    return;
  }
  el.innerHTML = logs
    .map(
      (l) => `
    <div class="log-row">
      <div class="muted">${new Date(l.timestamp).toLocaleString()} · @${escapeHtml(l.authorHandle)} · ${escapeHtml(l.niche)} · <strong>${l.outcome}</strong> · <a href="${escapeHtml(l.tweetUrl)}" target="_blank" rel="noopener noreferrer" style="color:var(--accent)">View Post</a></div>
      <div style="margin-top:4px;"><strong>Reply:</strong> ${escapeHtml(l.replyText)}</div>
      ${l.filterDetails ? `<div class="muted" style="margin-top:2px;">Filter: ${escapeHtml(l.filterDetails)}</div>` : ''}
      ${l.error ? `<div style="color:var(--red); font-size:12px;">Error: ${escapeHtml(l.error)}</div>` : ''}
    </div>`,
    )
    .join('');
}

$('saveBtn').addEventListener('click', async () => {
  const existing = await getConfig();
  const updated: ExtensionConfig = {
    ...existing,
    anthropicApiKey: $<HTMLInputElement>('apiKey').value.trim(),
    claudeModel: $<HTMLSelectElement>('claudeModel').value || 'claude-haiku-4-5',
    typesafeApiKey: $<HTMLInputElement>('typesafeApiKey').value.trim(),
    mode: $<HTMLSelectElement>('mode').value as OperatingMode,
    reuseBackgroundTab: $<HTMLInputElement>('reuseBackgroundTab').checked,
    dailyTargetMin: Number($<HTMLInputElement>('dailyTargetMin').value) || 50,
    dailyTargetMax: Number($<HTMLInputElement>('dailyTargetMax').value) || 100,
    activeHoursStart: Number($<HTMLInputElement>('activeHoursStart').value) || 0,
    activeHoursEnd: Number($<HTMLInputElement>('activeHoursEnd').value) || 23,
    minDelayMinutes: Number($<HTMLInputElement>('minDelayMinutes').value) || 6,
    maxDelayMinutes: Number($<HTMLInputElement>('maxDelayMinutes').value) || 18,
    typingSpeed: {
      minMs: Number($<HTMLInputElement>('typingMinMs').value) || 35,
      maxMs: Number($<HTMLInputElement>('typingMaxMs').value) || 95,
    },
    dailyPost: {
      enabled: $<HTMLInputElement>('dailyPostEnabled').checked,
      frequency: ($<HTMLSelectElement>('dailyPostFrequency').value as '4_5_per_week' | 'daily') || '4_5_per_week',
      windowStart: $<HTMLInputElement>('dailyPostStart').value.trim() || '19:30',
      windowEnd: $<HTMLInputElement>('dailyPostEnd').value.trim() || '21:30',
      template: $<HTMLTextAreaElement>('dailyPostTemplate').value.trim(),
      varyWithClaude: $<HTMLInputElement>('dailyPostVary').checked,
    },
    productPosts: {
      enabled: document.getElementById('productPostsEnabled')
        ? $<HTMLInputElement>('productPostsEnabled').checked
        : false,
      publishMode: document.getElementById('productPublishMode')
        ? ($<HTMLSelectElement>('productPublishMode').value as 'approval' | 'auto')
        : 'approval',
      morningStart: document.getElementById('morningPostStart')
        ? $<HTMLInputElement>('morningPostStart').value || '09:30'
        : '09:30',
      morningEnd: document.getElementById('morningPostEnd')
        ? $<HTMLInputElement>('morningPostEnd').value || '11:30'
        : '11:30',
      eveningStart: document.getElementById('eveningPostStart')
        ? $<HTMLInputElement>('eveningPostStart').value || '19:00'
        : '19:00',
      eveningEnd: document.getElementById('eveningPostEnd')
        ? $<HTMLInputElement>('eveningPostEnd').value || '21:00'
        : '21:00',
      bridgeUrl: document.getElementById('bridgeUrl')
        ? $<HTMLInputElement>('bridgeUrl').value.trim() || 'http://127.0.0.1:4789'
        : 'http://127.0.0.1:4789',
      productsText: document.getElementById('productsText')
        ? $<HTMLTextAreaElement>('productsText').value.trim()
        : '',
      manualNotes: document.getElementById('manualNotes')
        ? $<HTMLTextAreaElement>('manualNotes').value.trim()
        : '',
    },
    engagement: {
      replyToMentionsEnabled: $<HTMLInputElement>('replyToMentionsEnabled').checked,
      maxMentionRepliesPerDay: Number($<HTMLInputElement>('maxMentionRepliesPerDay').value) || 20,
      followBackEnabled: $<HTMLInputElement>('followBackEnabled').checked,
      maxFollowBacksPerDay: Number($<HTMLInputElement>('maxFollowBacksPerDay').value) || 12,
      followerSyncEnabled: $<HTMLInputElement>('followerSyncEnabled').checked,
    },
    xHandle: $<HTMLInputElement>('xHandle').value.trim().replace(/^@/, ''),
    discoverySource: $<HTMLSelectElement>('discoverySource').value as DiscoverySource,
    handshake: {
      enabled: $<HTMLInputElement>('handshakeEnabled').checked,
      dailyTarget: Number($<HTMLInputElement>('handshakeDailyTarget').value) || 15,
      minDelayMinutes: Number($<HTMLInputElement>('handshakeMinDelay').value) || 12,
      maxDelayMinutes: Number($<HTMLInputElement>('handshakeMaxDelay').value) || 30,
      followOnConnect: $<HTMLInputElement>('handshakeFollow').checked,
      queries: $<HTMLTextAreaElement>('handshakeQueries').value
        .split('\n')
        .map((s) => s.trim())
        .filter(Boolean),
    },
    userBio: $<HTMLTextAreaElement>('userBio').value.trim(),
    niches: $<HTMLTextAreaElement>('niches').value
      .split('\n')
      .map((s) => s.trim())
      .filter(Boolean),
    communityUrls: $<HTMLTextAreaElement>('communityUrls').value
      .split('\n')
      .map((s) => s.trim())
      .filter(Boolean),
    personaPrompt: $<HTMLTextAreaElement>('personaPrompt').value.trim(),
    filters: {
      minFollowers: Math.max(0, Number($<HTMLInputElement>('minFollowers').value) || 0),
      maxFollowers: Math.max(0, Number($<HTMLInputElement>('maxFollowers').value) || 0),
      minLikes: Number($<HTMLInputElement>('minLikes').value) || 0,
      maxAgeHours: Number($<HTMLInputElement>('maxAgeHours').value) || 24,
      authorCooldownHours: Number($<HTMLInputElement>('authorCooldownHours').value) || 48,
      blockedWords: $<HTMLInputElement>('blockedWords').value
        .split(',')
        .map((s) => s.trim())
        .filter(Boolean),
      skipReplies: $<HTMLInputElement>('skipReplies').checked,
    },
  };

  await saveConfig(updated);
  await chrome.runtime.sendMessage({ type: 'CONFIG_UPDATED' });

  const statusEl = $('saveStatus');
  statusEl.textContent = 'Settings saved!';
  setTimeout(() => {
    statusEl.textContent = '';
  }, 2500);
});

$('testApiBtn').addEventListener('click', async () => {
  const apiKey = $<HTMLInputElement>('apiKey').value.trim();
  const model = $<HTMLSelectElement>('claudeModel').value || 'claude-haiku-4-5';
  const resultEl = $('testApiResult');
  if (!apiKey) {
    resultEl.textContent = 'Enter an Anthropic API key first.';
    resultEl.style.color = 'var(--red)';
    return;
  }
  resultEl.textContent = 'Testing...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'TEST_API_KEY', apiKey, model })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res?.message ?? 'No response from background worker (refresh this page).';
    resultEl.style.color = res?.ok ? 'var(--green)' : 'var(--red)';
  } catch (err) {
    resultEl.textContent =
      (err instanceof Error ? err.message : String(err)) + ' — refresh this Settings tab after reloading the extension.';
    resultEl.style.color = 'var(--red)';
  }
});

$('testJevBtn').addEventListener('click', async () => {
  const apiKey = $<HTMLInputElement>('typesafeApiKey').value.trim();
  const resultEl = $('testJevResult');
  if (!apiKey) {
    resultEl.textContent = 'Enter a TypeSafe AI API key first.';
    resultEl.style.color = 'var(--red)';
    return;
  }
  resultEl.textContent = 'Testing...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'TEST_JEV_KEY', apiKey })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res?.message ?? 'No response from background worker (refresh this page).';
    resultEl.style.color = res?.ok ? 'var(--green)' : 'var(--red)';
  } catch (err) {
    resultEl.textContent =
      (err instanceof Error ? err.message : String(err)) + ' — refresh this Settings tab after reloading the extension.';
    resultEl.style.color = 'var(--red)';
  }
});

$('clearLogsBtn').addEventListener('click', async () => {
  await clearLogs();
  await loadAll();
});

$('runDailyPostNowBtn').addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('runDailyPostNowBtn');
  const resultEl = $('dailyPostResult');
  btn.disabled = true;
  resultEl.textContent = 'Posting...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'RUN_DAILY_POST_NOW' })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res.message;
    resultEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    resultEl.textContent = err instanceof Error ? err.message : String(err);
    resultEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

$('runMentionsNowBtn').addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('runMentionsNowBtn');
  const resultEl = $('mentionsResult');
  btn.disabled = true;
  resultEl.textContent = 'Checking...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'RUN_MENTIONS_NOW' })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res.message;
    resultEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    resultEl.textContent = err instanceof Error ? err.message : String(err);
    resultEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

$('runFollowBackNowBtn').addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('runFollowBackNowBtn');
  const resultEl = $('followBackResult');
  btn.disabled = true;
  resultEl.textContent = 'Checking...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'RUN_FOLLOW_BACK_NOW' })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res.message;
    resultEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    resultEl.textContent = err instanceof Error ? err.message : String(err);
    resultEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

$('runHandshakeNowBtn').addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('runHandshakeNowBtn');
  const resultEl = $('handshakeResult');
  btn.disabled = true;
  resultEl.textContent = 'Searching connect posts...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'RUN_HANDSHAKE_NOW' })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res.message;
    resultEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    resultEl.textContent = err instanceof Error ? err.message : String(err);
    resultEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

$('runFollowerSyncNowBtn')?.addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('runFollowerSyncNowBtn');
  const resultEl = $('followerSyncResult');
  btn.disabled = true;
  resultEl.textContent = 'Syncing followers list...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'RUN_FOLLOWER_SYNC_NOW' })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res.message;
    resultEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    resultEl.textContent = err instanceof Error ? err.message : String(err);
    resultEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

$('testBridgeBtn')?.addEventListener('click', async () => {
  const statusEl = $('bridgeStatus');
  const bridgeUrl = $<HTMLInputElement>('bridgeUrl').value.trim() || 'http://127.0.0.1:4789';
  statusEl.textContent = 'Checking bridge...';
  const res = (await chrome.runtime.sendMessage({ type: 'TEST_BRIDGE', bridgeUrl })) as {
    ok: boolean;
    message: string;
  };
  statusEl.textContent = res.message;
  statusEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
});

$('runProductPostNowBtn')?.addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('runProductPostNowBtn');
  const resultEl = $('productPostResult');
  btn.disabled = true;
  resultEl.textContent = 'Generating post draft...';
  resultEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'RUN_PRODUCT_POST_NOW' })) as {
      ok: boolean;
      message: string;
    };
    resultEl.textContent = res.message;
    resultEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    resultEl.textContent = err instanceof Error ? err.message : String(err);
    resultEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

$('generateHooksBtn')?.addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('generateHooksBtn');
  const statusEl = $('hookLabStatus');
  const idea = $<HTMLTextAreaElement>('hookIdea').value;
  const format = $<HTMLSelectElement>('hookFormat').value as PostFormat;
  const useBridge = $<HTMLInputElement>('hookUseBridge').checked;
  btn.disabled = true;
  statusEl.textContent = 'Generating 10 hooks...';
  statusEl.style.color = 'var(--muted)';
  try {
    const res = (await chrome.runtime.sendMessage({
      type: 'GENERATE_HOOKS',
      idea,
      format,
      useBridge,
    })) as { ok: boolean; message: string };
    statusEl.textContent = res.message;
    statusEl.style.color = res.ok ? 'var(--green)' : 'var(--red)';
    await refreshQueueAndLogs();
  } catch (err) {
    statusEl.textContent = err instanceof Error ? err.message : String(err);
    statusEl.style.color = 'var(--red)';
  } finally {
    btn.disabled = false;
  }
});

loadAll();
