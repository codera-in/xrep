export type OperatingMode = 'auto' | 'approval' | 'dry_run';

export type ExtensionStatus =
  | 'idle'
  | 'running'
  | 'paused_challenge'
  | 'paused_rate_limit'
  | 'paused_logged_out'
  | 'error';

export interface TweetFilters {
  minLikes: number;
  maxAgeHours: number;
  minFollowers: number;
  maxFollowers: number;
  authorCooldownHours: number;
  blockedWords: string[];
  skipReplies: boolean;
}

export interface TypingSpeedRange {
  minMs: number;
  maxMs: number;
}

export interface DailyPostConfig {
  enabled: boolean;
  frequency: '4_5_per_week' | 'daily';
  windowStart: string; // "HH:MM" 24h local
  windowEnd: string;   // "HH:MM" 24h local
  template: string;
  varyWithClaude: boolean;
  /** 'zernio': XRep Studio schedules the check-in on Zernio and Chrome never posts it. */
  via?: 'zernio' | 'chrome';
}

export interface EngagementConfig {
  replyToMentionsEnabled: boolean;
  maxMentionRepliesPerDay: number;
  followBackEnabled: boolean;
  maxFollowBacksPerDay: number;
  followerSyncEnabled?: boolean;
}

export type DiscoverySource = 'both' | 'search' | 'home';

export interface HandshakeConfig {
  enabled: boolean;
  dailyTarget: number;
  minDelayMinutes: number;
  maxDelayMinutes: number;
  followOnConnect: boolean;
  queries: string[];
}

export type PostFormat =
  | 'breakdown'
  | 'build_in_public'
  | 'tutorial'
  | 'hot_take'
  | 'one_liner'
  | 'question';

export type PostDriver =
  | 'Bookmarks + Follows'
  | 'Follows + Replies'
  | 'Replies'
  | 'Reposts';

export type PostSlot = 'morning_tech' | 'evening_buildlog' | 'on_demand';

export interface ProductPostsConfig {
  enabled: boolean;
  publishMode: 'approval' | 'auto';
  morningStart: string;
  morningEnd: string;
  eveningStart: string;
  eveningEnd: string;
  bridgeUrl: string;
  productsText: string;
  manualNotes: string;
}

export interface ExtensionConfig {
  enabled: boolean;
  mode: OperatingMode;
  /** Keys are held by the Mac app's Keychain. The extension never keeps one; these fields only carry
   * a key typed into the options page to the Mac app, and read back as ''. */
  anthropicApiKey: string;
  claudeModel: string;
  typesafeApiKey: string;
  /** Reported by the Mac app (GET /settings → keysSaved). The extension uses these to decide whether
   * Claude and Jev are available. Never sent back to the Mac app. */
  anthropicKeySaved?: boolean;
  typesafeKeySaved?: boolean;
  dailyTargetMin: number;
  dailyTargetMax: number;
  activeHoursStart: number; // 0-23 local hour
  activeHoursEnd: number;   // 0-23 local hour
  minDelayMinutes: number;
  maxDelayMinutes: number;
  niches: string[];
  communityUrls: string[];
  discoverySource?: DiscoverySource;
  xHandle?: string;
  reuseBackgroundTab: boolean;
  userBio: string;
  personaPrompt: string;
  filters: TweetFilters;
  typingSpeed: TypingSpeedRange;
  dailyPost: DailyPostConfig;
  productPosts?: ProductPostsConfig;
  engagement: EngagementConfig;
  handshake: HandshakeConfig;
  /**
   * Off by default. Gates follower counts, follower-list scans and the follower sync.
   * Turn on only when analytics is wanted again; see docs/hld/reply-drafter.md.
   */
  analyticsEnabled?: boolean;
}

export type TrackName =
  | 'auto_reply'
  | 'handshake'
  | 'daily_post'
  | 'mentions'
  | 'follow_back'
  | 'product_posts';

export interface TriggerLogEntry {
  id: string;
  timestamp: number;
  track: TrackName;
  trigger: 'alarm' | 'manual';
  candidatesScanned: number;
  skippedCount: number;
  sentCount: number;
  outcome: 'sent' | 'queued' | 'dry_run' | 'skipped' | 'deferred' | 'failed';
  reason?: string;
}

export interface DailyStats {
  date: string; // YYYY-MM-DD local
  todayTarget: number;
  repliesSent: number;
  mentionRepliesSent: number;
  followBacksSent: number;
  handshakesSent: number;
  productPostsSent?: number;
  triggerCounts?: Partial<Record<TrackName, number>>;
  lastRunAt?: number;
  nextRunAt?: number;
  lastHandshakeAt?: number;
  nextHandshakeAt?: number;
  lastDailyPostDate?: string;
  lastDailyPostAt?: number;
  recentDailyPostDates?: string[];
  nextDailyPostAt?: number;
  lastProductPostAt?: number;
  nextProductPostAt?: number;
  lastMentionAt?: number;
  nextMentionAt?: number;
  lastFollowBackAt?: number;
  nextFollowBackAt?: number;
  nextFollowerSyncAt?: number;
  lastAnyActionAt?: number;
  cooldownUntil?: number;
  status: ExtensionStatus;
  statusMessage?: string;
  runProgress?: number;
  runStep?: string;
  managedTabId?: number;
  /** XRep's own Chrome window, opened behind the owner's, so automation never switches their tabs. */
  managedWindowId?: number;
}

export interface TweetCandidate {
  tweetId: string;
  authorHandle: string;
  authorName: string;
  text: string;
  timestampIso: string;
  likeCount: number;
  replyCount: number;
  isPromoted: boolean;
  isReply: boolean;
  url: string;
  authorFollowers?: number;
}

export interface ReplyLogEntry {
  id: string;
  timestamp: number;
  tweetId: string;
  tweetUrl: string;
  authorHandle: string;
  tweetSnippet: string;
  replyText: string;
  niche: string;
  outcome: 'sent' | 'queued' | 'dry_run' | 'skipped' | 'failed';
  filterDetails?: string;
  error?: string;
}

export interface QueuedReply {
  id: string;
  createdAt: number;
  tweetId: string;
  tweetUrl: string;
  authorHandle: string;
  tweetText: string;
  replyText: string;
  niche: string;
}

export interface QueuedPost {
  id: string;
  createdAt: number;
  slot: PostSlot;
  format: PostFormat;
  driver: PostDriver;
  title: string;
  postText: string;
  sourceSummary: string;
}

export type StudioAgentId =
  | 'researcher'
  | 'post_mortem'
  | 'news_radar'
  | 'hook_lab'
  | 'reply_radar'
  | 'analytics_coach';

export interface StudioReportItem {
  title: string;
  detail: string;
  url?: string;
  hookText?: string;
  format?: PostFormat;
}

export interface StudioAgentReport {
  agentId: StudioAgentId;
  updatedAt: number;
  summary: string;
  items: StudioReportItem[];
}

export type StudioState = Partial<Record<StudioAgentId, StudioAgentReport>>;

export interface BridgeContext {
  repos: Array<{ name: string; recentCommits: string[]; techStack: string[] }>;
  claudeHighlights: string[];
  generatedAt: number;
}

export type BackgroundMessage =
  | { type: 'GET_STATE' }
  | { type: 'DEBUG_LOG'; level: 'ERROR' | 'WARN' | 'INFO' | 'DEBUG'; source: string; message: string }
  | { type: 'SET_ENABLED'; enabled: boolean }
  | { type: 'RUN_NOW' }
  | { type: 'RUN_TRACK_NOW'; track: 'replies' | 'handshake' | 'checkin' | 'mentions' | 'followBack' }
  | { type: 'RUN_DAILY_POST_NOW' }
  | { type: 'RUN_PRODUCT_POST_NOW'; slot?: PostSlot; format?: PostFormat }
  | { type: 'RUN_MENTIONS_NOW' }
  | { type: 'RUN_FOLLOW_BACK_NOW' }
  | { type: 'RUN_HANDSHAKE_NOW' }
  | { type: 'RUN_FOLLOWER_SYNC_NOW' }
  | { type: 'APPROVE_QUEUED'; id: string; editedText?: string }
  | { type: 'DISCARD_QUEUED'; id: string }
  | { type: 'APPROVE_POST'; id: string; editedText?: string }
  | { type: 'DISCARD_POST'; id: string }
  | { type: 'RUN_STUDIO_AGENT'; agentId: StudioAgentId }
  | { type: 'GENERATE_HOOKS'; idea: string; format: PostFormat; useBridge: boolean }
  | { type: 'EXPAND_HOOK_TO_POST'; hookText: string; format: PostFormat; idea?: string }
  | { type: 'TEST_BRIDGE'; bridgeUrl: string }
  | { type: 'TEST_API_KEY'; apiKey: string; model: string }
  | { type: 'TEST_JEV_KEY'; apiKey: string }
  | { type: 'POLL_DESKTOP_NOW' }
  | { type: 'CONFIG_UPDATED' }
  | { type: 'REPLY_BUDGET' }
  | {
      type: 'REPLY_DRAFT';
      platform: 'x' | 'linkedin';
      accountId: string;
      postUrl: string;
      postText: string;
      authorName: string;
      existingText: string;
      profileLabel: string;
      profileKind: 'personal' | 'company_page';
    }
  | { type: 'REPLY_TYPED'; platform: 'x' | 'linkedin'; accountId: string; postUrl: string; charCount: number }
  /** Has the owner already replied to this post? Also returns their X handle, for checking the page. */
  | { type: 'REPLY_STATUS'; postUrl: string }
  /** Asked by the drafter: is XRep's automation driving this tab right now? */
  | { type: 'IS_AUTOMATION_TAB' }
  | { type: 'BOOKMARKS_CAPTURED'; items: BookmarkPayload[] }
  | { type: 'SYNC_BOOKMARKS_NOW'; platform: 'x' | 'linkedin' };

export type ContentMessage =
  | { type: 'SYNC_BOOKMARKS'; platform: 'x' | 'linkedin'; knownIds: string[]; maxItems?: number }
  | { type: 'SCAN_TWEETS'; filters: TweetFilters; excludeTweetIds: string[]; cooldownHandles: string[] }
  | { type: 'SCAN_MENTIONS'; excludeTweetIds: string[]; maxAgeHours: number }
  | { type: 'GET_FOLLOWER_COUNT'; handle: string }
  | { type: 'POST_REPLY'; tweetId: string; replyText: string; typingSpeed: TypingSpeedRange; dryRun: boolean }
  /** Send a reply from X's compose page (x.com/intent/post?in_reply_to=…), already open in the tab. */
  | { type: 'POST_REPLY_COMPOSE_PAGE'; replyText: string; dryRun: boolean }
  | { type: 'PUBLISH_POST'; postText: string; typingSpeed: TypingSpeedRange; dryRun: boolean }
  | { type: 'FOLLOW_BACK_FOLLOWERS'; maxCount: number; dryRun: boolean }
  | { type: 'FOLLOW_ON_PAGE'; handle: string; dryRun: boolean }
  | { type: 'SCAN_FOLLOWERS'; maxFollowersToScan?: number }
  | { type: 'LI_PUBLISH_POST'; postText: string; dryRun: boolean }
  | { type: 'LI_PUBLISH_COMMENT'; commentText: string; dryRun: boolean }
  | { type: 'LI_SCAN_FEED' }
  /** Whether the page is drawn ('visible') or hidden behind other windows / minimized. */
  | { type: 'PAGE_VISIBILITY' }
  /** XRep is about to move its own tab: no "Leave site?" dialog for a composer it left text in. */
  | { type: 'ALLOW_LEAVE' };

export interface BookmarkPayload {
  platform: 'x' | 'linkedin';
  postId: string;
  postUrl: string;
  authorName: string;
  authorHandle: string;
  rawText: string;
  externalLinks?: string[];
  savedAt?: string;
}

export type BookmarkSyncResult =
  | { ok: true; items: BookmarkPayload[]; note?: string }
  | { ok: false; reason: 'logged_out' | 'challenge' | 'rate_limited' | 'error'; message: string };

export interface DesktopJob {
  id: string;
  accountId: string;
  accountLabel: string;
  platform: 'x' | 'linkedin';
  action: 'PUBLISH_POST' | 'PUBLISH_REPLY' | 'SCAN_FEED' | 'SYNC_BOOKMARKS';
  text: string;
  targetUrl?: string;
  dryRun: boolean;
}

export interface DesktopBridgeStatus {
  connected: boolean;
  lastPollAt?: number;
  currentJob?: string;
  recentExecutions: Array<{
    id: string;
    timestamp: number;
    accountLabel: string;
    action: string;
    ok: boolean;
    message: string;
  }>;
}

export interface FollowerDiffEntry {
  date: string;
  syncedAt: number;
  totalCount: number;
  newFollowers: string[];
  unfollowers: string[];
  complete: boolean;
}

export interface FollowerTrackerState {
  snapshot: string[];
  lastSyncedAt?: number;
  history: FollowerDiffEntry[];
}

export type FollowerScanResult =
  | { ok: true; handles: string[]; complete: boolean }
  | { ok: false; reason: 'logged_out' | 'challenge' | 'rate_limited' | 'error'; message: string };

export type FollowBackResult =
  | { ok: true; followedHandles: string[] }
  | { ok: false; reason: 'logged_out' | 'challenge' | 'rate_limited' | 'error'; message: string };

export type FollowerCountResult =
  | { ok: true; followers: number }
  | { ok: false; message: string };

export type ScanResult =
  | { ok: true; tweets: TweetCandidate[]; diagnostics?: string }
  | { ok: false; reason: 'logged_out' | 'challenge' | 'rate_limited' | 'error'; message: string };

export type PostResult =
  | { ok: true }
  | { ok: false; reason: 'not_found' | 'challenge' | 'rate_limited' | 'logged_out' | 'error'; message: string };
