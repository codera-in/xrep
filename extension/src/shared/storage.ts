import { bridgeUrlFor } from './bridge';
import type {
  DailyStats,
  ExtensionConfig,
  FollowerTrackerState,
  QueuedPost,
  QueuedReply,
  ReplyLogEntry,
  StudioAgentId,
  StudioAgentReport,
  StudioState,
  TriggerLogEntry,
} from './types';

export const DEFAULT_PERSONA_PROMPT = `You are a casual, authentic indie builder and tech founder engaging on X (Twitter).
Write a short, punchy 1-sentence reply (under 140 characters) that adds genuine value, shares a quick relatable thought, or asks a simple follow-up question.
Style rules:
- write everything in all lowercase letters only (never capitalize the first letter or "i").
- include 1 or 2 varied natural emojis (rotate across different emojis like 🙌, 🚀, 💯, 🤝, ⚡, 🧠, 😂, 🔥 — don't overuse 😅 or 👀).
- vary your sentence openings naturally (never start with "ngl" or "tbh"); occasionally include 1 small casual typo so it feels typed fast on a phone.
- never use hashtags or ai clichés like "great post!" or "game changer".`;

export const DEFAULT_CONFIG: ExtensionConfig = {
  enabled: false,
  mode: 'auto',
  anthropicApiKey: '',
  claudeModel: 'haiku',
  typesafeApiKey: '',
  dailyTargetMin: 50,
  dailyTargetMax: 100,
  activeHoursStart: 6,
  activeHoursEnd: 23,
  minDelayMinutes: 6,
  maxDelayMinutes: 18,
  niches: [
    '#buildinpublic',
    '"build in public"',
    '#indiehackers',
    'SaaS founder',
    'AI startup',
    'AI agents',
    'developer tools',
    'coding',
  ],
  communityUrls: [],
  discoverySource: 'both',
  xHandle: '',
  reuseBackgroundTab: true,
  userBio: '',
  personaPrompt: DEFAULT_PERSONA_PROMPT,
  filters: {
    minLikes: 0,
    maxAgeHours: 12,
    minFollowers: 200,
    // X labels AI-written replies under large accounts as "llm slop"; stay with smaller ones.
    maxFollowers: 10000,
    authorCooldownHours: 48,
    blockedWords: [
      'giveaway',
      'airdrop',
      'crypto scam',
      'dm me',
      'follow back',
      'hiring',
      'job',
      'jobs',
      'apply now',
      'career',
      'salary',
      'recruiter',
      'internship',
    ],
    skipReplies: true,
  },
  typingSpeed: {
    minMs: 35,
    maxMs: 95,
  },
  dailyPost: {
    enabled: false,
    frequency: '4_5_per_week',
    windowStart: '19:30',
    windowEnd: '21:30',
    template:
      'building in public, one small ship at a time. always happy to swap notes with other devs, designers and founders 🚀',
    varyWithClaude: true,
  },
  productPosts: {
    enabled: false,
    publishMode: 'approval',
    morningStart: '09:30',
    morningEnd: '11:30',
    eveningStart: '19:00',
    eveningEnd: '21:00',
    bridgeUrl: 'http://127.0.0.1:4789',
    productsText: '',
    manualNotes: '',
  },
  analyticsEnabled: false,
  engagement: {
    replyToMentionsEnabled: false,
    maxMentionRepliesPerDay: 20,
    followBackEnabled: false,
    maxFollowBacksPerDay: 12,
    followerSyncEnabled: false,
  },
  handshake: {
    enabled: false,
    dailyTarget: 15,
    minDelayMinutes: 12,
    maxDelayMinutes: 30,
    followOnConnect: true,
    queries: [
      '"let\'s connect" (indie OR SaaS OR "build in public" OR AI OR "mobile apps")',
      '"looking to connect" (developer OR founder OR "indie hacking" OR "claude code")',
      '"drop your project" OR "what are you building" (indie OR AI OR app)',
      '"just launched" "let\'s connect"',
    ],
  },
};

const STORAGE_KEYS = {
  CONFIG: 'xrep_config',
  STATS: 'xrep_stats',
  REPLIED_IDS: 'xrep_replied_ids',
  AUTHOR_COOLDOWNS: 'xrep_author_cooldowns',
  LOGS: 'xrep_logs',
  TRIGGER_LOGS: 'xrep_trigger_logs',
  QUEUE: 'xrep_queue',
  POST_QUEUE: 'xrep_post_queue',
  POST_HISTORY: 'xrep_post_history',
  STUDIO_STATE: 'xrep_studio_state',
  FOLLOWER_CACHE: 'xrep_follower_cache',
  FOLLOWER_TRACKER: 'xrep_follower_tracker',
} as const;

const MAX_REPLIED_IDS = 2000;
const MAX_LOGS = 200;

export function getLocalDateString(date = new Date()): string {
  const y = date.getFullYear();
  const m = String(date.getMonth() + 1).padStart(2, '0');
  const d = String(date.getDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

export function randomIntInclusive(min: number, max: number, randomFn = Math.random): number {
  const lo = Math.min(min, max);
  const hi = Math.max(min, max);
  return Math.floor(randomFn() * (hi - lo + 1)) + lo;
}

const REMOTE_TTL_MS = 2000;

/**
 * Settings sync with the Mac app over the local bridge. Off under vitest, so that a test run
 * never overwrites the owner's real settings on a running Mac app.
 */
let bridgeSyncEnabled = (import.meta as unknown as { env?: { MODE?: string } }).env?.MODE !== 'test';
export function setBridgeSyncForTests(enabled: boolean): void {
  bridgeSyncEnabled = enabled;
  remoteCache = null;
}

let remoteCache: { at: number; value: ExtensionConfig | null } | null = null;

async function readRemoteConfig(baseUrl: string): Promise<ExtensionConfig | null> {
  if (!bridgeSyncEnabled) return null;
  const now = Date.now();
  if (remoteCache && now - remoteCache.at < REMOTE_TTL_MS) return remoteCache.value;
  let value: ExtensionConfig | null = null;
  try {
    const res = await fetch(`${baseUrl}/settings`);
    if (res.ok) {
      const body = (await res.json()) as (Partial<ExtensionConfig> & { keysSaved?: Record<string, boolean> }) | null;
      if (body && typeof body === 'object' && Object.keys(body).length > 0) {
        const { keysSaved, ...settings } = body;
        value = mergeStoredConfig({
          ...settings,
          anthropicKeySaved: keysSaved?.anthropicApiKey === true,
          typesafeKeySaved: keysSaved?.typesafeApiKey === true,
        });
      }
    }
  } catch {
    value = null;
  }
  remoteCache = { at: now, value };
  return value;
}

/** The local copy, used when the Mac app is not reachable or has no settings yet. */
async function readLocalConfig(): Promise<ExtensionConfig> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.CONFIG);
  const stored = res[STORAGE_KEYS.CONFIG] as Partial<ExtensionConfig> | undefined;
  // With the Mac app unreachable, a key's presence is unknown, so report none. With sync off (tests and
  // offline builds) the local copy is the only source, so its flags are used as saved.
  return mergeStoredConfig(
    stored && {
      ...stored,
      anthropicKeySaved: bridgeSyncEnabled ? false : stored.anthropicKeySaved === true,
      typesafeKeySaved: bridgeSyncEnabled ? false : stored.typesafeKeySaved === true,
    },
  );
}

/** The owner's settings: from the Mac app when it is running, otherwise the local copy. */
export async function getConfig(): Promise<ExtensionConfig> {
  const local = await readLocalConfig();
  const remote = await readRemoteConfig(bridgeUrlFor(local));
  return remote ?? local;
}

/** "haiku" or "sonnet" from a family name or any versioned model ID. */
export function claudeFamily(model: string | undefined): 'haiku' | 'sonnet' {
  return (model ?? '').toLowerCase().includes('sonnet') ? 'sonnet' : 'haiku';
}

function mergeStoredConfig(stored: Partial<ExtensionConfig> | undefined): ExtensionConfig {
  if (!stored) return { ...DEFAULT_CONFIG };
  // Keys are never kept on the extension side (see ExtensionConfig.anthropicApiKey).
  // A family, never a version: the Mac sends the family's newest model (claude-sonnet-4-5 was retired).
  const migratedModel = claudeFamily(stored.claudeModel);
  return {
    ...DEFAULT_CONFIG,
    ...stored,
    anthropicApiKey: '',
    typesafeApiKey: '',
    anthropicKeySaved: stored.anthropicKeySaved === true,
    typesafeKeySaved: stored.typesafeKeySaved === true,
    analyticsEnabled: stored.analyticsEnabled === true,
    claudeModel: migratedModel,
    filters: { ...DEFAULT_CONFIG.filters, ...(stored.filters ?? {}) },
    typingSpeed: { ...DEFAULT_CONFIG.typingSpeed, ...(stored.typingSpeed ?? {}) },
    dailyPost: { ...DEFAULT_CONFIG.dailyPost, ...(stored.dailyPost ?? {}) },
    productPosts: { ...DEFAULT_CONFIG.productPosts!, ...(stored.productPosts ?? {}) },
    engagement: { ...DEFAULT_CONFIG.engagement, ...(stored.engagement ?? {}) },
    handshake: { ...DEFAULT_CONFIG.handshake, ...(stored.handshake ?? {}) },
  };
}

/** Saves the local copy and sends the whole config to the Mac app. A missing Mac app keeps the local copy. */
/**
 * Sends the whole config to the Mac app (keys included, so the Mac app can put them in the Keychain).
 * Once the Mac app has accepted it, the local copy keeps no keys. If the Mac app is not running, the
 * local copy is kept as it was and Claude and Jev stay unavailable until the next save.
 */
export async function saveConfig(config: ExtensionConfig): Promise<void> {
  remoteCache = null;
  // The availability flags come from the Mac app. They are never sent back or kept.
  const settings: Partial<ExtensionConfig> = { ...config };
  delete settings.anthropicKeySaved;
  delete settings.typesafeKeySaved;

  let savedToMac = false;
  if (bridgeSyncEnabled) {
    try {
      const res = await fetch(`${bridgeUrlFor(config)}/settings`, {
        method: 'PUT',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify(settings),
      });
      savedToMac = res.ok;
    } catch {
      savedToMac = false;
    }
  }
  remoteCache = null;

  const local: ExtensionConfig = savedToMac ? { ...config, anthropicApiKey: '', typesafeApiKey: '' } : config;
  await chrome.storage.local.set({ [STORAGE_KEYS.CONFIG]: local });
}

/**
 * Changes a few fields of the settings without touching the rest. It applies `change` to the Mac
 * app's latest settings (fresh, not cached) and saves those. Saving a whole copy read earlier used to
 * switch tracks back off that the owner had turned on in the Mac app meanwhile. If the Mac app is not
 * reachable, only the local copy changes, so a stale or default copy never overwrites its settings.
 */
export async function updateConfig(change: (config: ExtensionConfig) => void): Promise<ExtensionConfig> {
  const local = await readLocalConfig();
  remoteCache = null;
  const latest = await readRemoteConfig(bridgeUrlFor(local));
  if (latest) {
    change(latest);
    await saveConfig(latest);
    return latest;
  }
  change(local);
  await chrome.storage.local.set({ [STORAGE_KEYS.CONFIG]: local });
  return local;
}

export async function ensureTodayStats(config: ExtensionConfig, now = new Date()): Promise<DailyStats> {
  const today = getLocalDateString(now);
  const res = await chrome.storage.local.get(STORAGE_KEYS.STATS);
  const existing = res[STORAGE_KEYS.STATS] as DailyStats | undefined;

  if (existing && existing.date === today) {
    return {
      ...existing,
      mentionRepliesSent: existing.mentionRepliesSent ?? 0,
      followBacksSent: existing.followBacksSent ?? 0,
      handshakesSent: existing.handshakesSent ?? 0,
      productPostsSent: existing.productPostsSent ?? 0,
      triggerCounts: existing.triggerCounts ?? {},
    };
  }

  const fresh: DailyStats = {
    date: today,
    todayTarget: randomIntInclusive(config.dailyTargetMin, config.dailyTargetMax),
    repliesSent: 0,
    mentionRepliesSent: 0,
    followBacksSent: 0,
    handshakesSent: 0,
    productPostsSent: 0,
    triggerCounts: {},
    status: existing?.status === 'paused_challenge' || existing?.status === 'paused_logged_out'
      ? existing.status
      : 'idle',
    statusMessage: existing?.statusMessage,
    lastDailyPostDate: existing?.lastDailyPostDate,
    lastDailyPostAt: existing?.lastDailyPostAt,
    recentDailyPostDates: existing?.recentDailyPostDates,
    nextDailyPostAt: existing?.nextDailyPostAt,
    lastHandshakeAt: existing?.lastHandshakeAt,
    nextHandshakeAt: existing?.nextHandshakeAt,
    lastMentionAt: existing?.lastMentionAt,
    nextMentionAt: existing?.nextMentionAt,
    lastFollowBackAt: existing?.lastFollowBackAt,
    nextFollowBackAt: existing?.nextFollowBackAt,
    lastAnyActionAt: existing?.lastAnyActionAt,
    cooldownUntil: existing?.cooldownUntil,
    managedTabId: existing?.managedTabId,
    managedWindowId: existing?.managedWindowId,
  };
  await chrome.storage.local.set({ [STORAGE_KEYS.STATS]: fresh });
  return fresh;
}

/** Today's stats as stored, without creating a new day (for reporting counts to the Mac app). */
export async function getStoredStats(): Promise<DailyStats | undefined> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.STATS);
  return res[STORAGE_KEYS.STATS] as DailyStats | undefined;
}

export async function saveStats(stats: DailyStats): Promise<void> {
  await chrome.storage.local.set({ [STORAGE_KEYS.STATS]: stats });
}

export async function getRepliedTweetIds(): Promise<string[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.REPLIED_IDS);
  return (res[STORAGE_KEYS.REPLIED_IDS] as string[] | undefined) ?? [];
}

export async function getActiveCooldownHandles(cooldownHours: number, nowMs = Date.now()): Promise<string[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.AUTHOR_COOLDOWNS);
  const map = (res[STORAGE_KEYS.AUTHOR_COOLDOWNS] as Record<string, number> | undefined) ?? {};
  const cutoff = nowMs - cooldownHours * 3600 * 1000;
  const active: string[] = [];
  for (const [handle, ts] of Object.entries(map)) {
    if (ts >= cutoff) {
      active.push(handle.toLowerCase());
    }
  }
  return active;
}

export async function recordRepliedTweet(tweetId: string, authorHandle: string, nowMs = Date.now()): Promise<void> {
  const res = await chrome.storage.local.get([STORAGE_KEYS.REPLIED_IDS, STORAGE_KEYS.AUTHOR_COOLDOWNS]);
  const ids = (res[STORAGE_KEYS.REPLIED_IDS] as string[] | undefined) ?? [];
  const cooldowns = (res[STORAGE_KEYS.AUTHOR_COOLDOWNS] as Record<string, number> | undefined) ?? {};

  if (!ids.includes(tweetId)) {
    ids.push(tweetId);
  }
  const trimmedIds = ids.length > MAX_REPLIED_IDS ? ids.slice(ids.length - MAX_REPLIED_IDS) : ids;

  if (authorHandle) {
    cooldowns[authorHandle.toLowerCase()] = nowMs;
  }
  // Prune cooldowns older than 14 days
  const pruneCutoff = nowMs - 14 * 24 * 3600 * 1000;
  for (const [h, ts] of Object.entries(cooldowns)) {
    if (ts < pruneCutoff) delete cooldowns[h];
  }

  await chrome.storage.local.set({
    [STORAGE_KEYS.REPLIED_IDS]: trimmedIds,
    [STORAGE_KEYS.AUTHOR_COOLDOWNS]: cooldowns,
  });
}

export async function getLogs(): Promise<ReplyLogEntry[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.LOGS);
  return (res[STORAGE_KEYS.LOGS] as ReplyLogEntry[] | undefined) ?? [];
}

export async function appendLog(entry: ReplyLogEntry): Promise<void> {
  const logs = await getLogs();
  logs.unshift(entry);
  const trimmed = logs.slice(0, MAX_LOGS);
  await chrome.storage.local.set({ [STORAGE_KEYS.LOGS]: trimmed });
}

export async function clearLogs(): Promise<void> {
  await chrome.storage.local.set({
    [STORAGE_KEYS.LOGS]: [],
    [STORAGE_KEYS.TRIGGER_LOGS]: [],
  });
}

export async function getTriggerLogs(): Promise<TriggerLogEntry[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.TRIGGER_LOGS);
  return (res[STORAGE_KEYS.TRIGGER_LOGS] as TriggerLogEntry[] | undefined) ?? [];
}

export async function appendTriggerLog(entry: TriggerLogEntry): Promise<void> {
  const logs = await getTriggerLogs();
  logs.unshift(entry);
  await chrome.storage.local.set({ [STORAGE_KEYS.TRIGGER_LOGS]: logs.slice(0, MAX_LOGS) });
}

export async function getQueue(): Promise<QueuedReply[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.QUEUE);
  return (res[STORAGE_KEYS.QUEUE] as QueuedReply[] | undefined) ?? [];
}

export async function addToQueue(item: QueuedReply): Promise<void> {
  const queue = await getQueue();
  queue.unshift(item);
  await chrome.storage.local.set({ [STORAGE_KEYS.QUEUE]: queue.slice(0, 100) });
}

export async function removeFromQueue(id: string): Promise<QueuedReply | undefined> {
  const queue = await getQueue();
  const idx = queue.findIndex((q) => q.id === id);
  if (idx === -1) return undefined;
  const [removed] = queue.splice(idx, 1);
  await chrome.storage.local.set({ [STORAGE_KEYS.QUEUE]: queue });
  return removed;
}

const FOLLOWER_CACHE_TTL_MS = 7 * 24 * 3600 * 1000;

export async function getCachedFollowerCount(handle: string, nowMs = Date.now()): Promise<number | null> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.FOLLOWER_CACHE);
  const cache = (res[STORAGE_KEYS.FOLLOWER_CACHE] as Record<string, { count: number; ts: number }> | undefined) ?? {};
  const entry = cache[handle.toLowerCase()];
  if (!entry || nowMs - entry.ts > FOLLOWER_CACHE_TTL_MS) return null;
  return entry.count;
}

export async function setCachedFollowerCount(handle: string, count: number, nowMs = Date.now()): Promise<void> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.FOLLOWER_CACHE);
  const cache = (res[STORAGE_KEYS.FOLLOWER_CACHE] as Record<string, { count: number; ts: number }> | undefined) ?? {};
  cache[handle.toLowerCase()] = { count, ts: nowMs };
  // Keep cache bounded
  const entries = Object.entries(cache);
  if (entries.length > 500) {
    entries.sort((a, b) => b[1].ts - a[1].ts);
    await chrome.storage.local.set({ [STORAGE_KEYS.FOLLOWER_CACHE]: Object.fromEntries(entries.slice(0, 500)) });
  } else {
    await chrome.storage.local.set({ [STORAGE_KEYS.FOLLOWER_CACHE]: cache });
  }
}

export async function getFollowerTrackerState(): Promise<FollowerTrackerState> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.FOLLOWER_TRACKER);
  const raw = res[STORAGE_KEYS.FOLLOWER_TRACKER] as Partial<FollowerTrackerState> | undefined;
  return {
    snapshot: raw?.snapshot ?? [],
    lastSyncedAt: raw?.lastSyncedAt,
    history: raw?.history ?? [],
  };
}

export async function saveFollowerTrackerState(state: FollowerTrackerState): Promise<void> {
  await chrome.storage.local.set({
    [STORAGE_KEYS.FOLLOWER_TRACKER]: {
      snapshot: state.snapshot,
      lastSyncedAt: state.lastSyncedAt,
      history: state.history.slice(0, 30),
    },
  });
}

export async function getPostQueue(): Promise<QueuedPost[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.POST_QUEUE);
  return (res[STORAGE_KEYS.POST_QUEUE] as QueuedPost[] | undefined) ?? [];
}

export async function addToPostQueue(item: QueuedPost): Promise<void> {
  const queue = await getPostQueue();
  queue.unshift(item);
  await chrome.storage.local.set({ [STORAGE_KEYS.POST_QUEUE]: queue.slice(0, 50) });
}

export async function removeFromPostQueue(id: string): Promise<QueuedPost | undefined> {
  const queue = await getPostQueue();
  const idx = queue.findIndex((q) => q.id === id);
  if (idx === -1) return undefined;
  const [removed] = queue.splice(idx, 1);
  await chrome.storage.local.set({ [STORAGE_KEYS.POST_QUEUE]: queue });
  return removed;
}

export async function getRecentPostTitles(): Promise<string[]> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.POST_HISTORY);
  return (res[STORAGE_KEYS.POST_HISTORY] as string[] | undefined) ?? [];
}

export async function recordPublishedPostTitle(title: string): Promise<void> {
  const history = await getRecentPostTitles();
  history.unshift(title);
  await chrome.storage.local.set({ [STORAGE_KEYS.POST_HISTORY]: history.slice(0, 30) });
}

export async function getStudioState(): Promise<StudioState> {
  const res = await chrome.storage.local.get(STORAGE_KEYS.STUDIO_STATE);
  return (res[STORAGE_KEYS.STUDIO_STATE] as StudioState | undefined) ?? {};
}

export async function saveStudioAgentReport(
  agentId: StudioAgentId,
  report: StudioAgentReport,
): Promise<StudioState> {
  const state = await getStudioState();
  state[agentId] = report;
  await chrome.storage.local.set({ [STORAGE_KEYS.STUDIO_STATE]: state });
  return state;
}
