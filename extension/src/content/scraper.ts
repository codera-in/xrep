import type { FollowerCountResult, FollowerScanResult, ScanResult, TweetCandidate, TweetFilters } from '../shared/types';
import {
  POST_ARTICLE_SELECTOR,
  countFromLabel,
  engagementButton,
  postTextElement,
  textWithoutComposer,
  timestampFromPostId,
} from './xDom';

const interceptedFollowersByHandle = new Map<string, number>();
const interceptedFollowerList = new Map<string, string>();
let lastFollowerPath = '';

if (typeof window !== 'undefined') {
  window.addEventListener('__xrep_graphql__', (ev: Event) => {
    try {
      const detail = (ev as CustomEvent<string>).detail;
      if (!detail) return;
      const payload = JSON.parse(detail) as {
        kind?: 'timeline' | 'followers';
        users?: Array<{ handle: string; followers: number }>;
        followerHandles?: string[];
      };
      for (const u of payload.users ?? []) {
        if (u.handle && typeof u.followers === 'number') {
          interceptedFollowersByHandle.set(u.handle.toLowerCase(), u.followers);
        }
      }
      if (payload.kind === 'followers' && (payload.followerHandles?.length ?? 0) > 0) {
        const currentPath = window.location?.pathname ?? '';
        if (lastFollowerPath && lastFollowerPath !== currentPath) {
          interceptedFollowerList.clear();
        }
        lastFollowerPath = currentPath;
        for (const h of payload.followerHandles ?? []) {
          const key = h.toLowerCase();
          if (!interceptedFollowerList.has(key)) {
            interceptedFollowerList.set(key, h);
          }
        }
      }
    } catch {
      // ignore malformed event payload
    }
  });
}

const CHALLENGE_PHRASES = ['verify your identity', 'unusual login activity', 'arkose', 'confirm you are human'];
const RATE_LIMIT_PHRASES = ['rate limit exceeded', 'you are unable to follow more people'];

/** Lower-cased page text, leaving out posts, the reply box and anything typed. */
export function pageTextOutsidePosts(doc: Document = document): string {
  if (!doc.body) return '';
  const parts: string[] = [];
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const parent = node.parentElement;
    if (!parent || parent.closest('article, [data-composer], textarea, [contenteditable="true"], script, style')) continue;
    const text = node.textContent?.trim();
    if (text) parts.push(text);
  }
  return parts.join(' ').toLowerCase();
}

export function detectPageIssue(): { reason: 'logged_out' | 'challenge' | 'rate_limited'; message: string } | null {
  const path = window.location.pathname.toLowerCase();
  if (path.includes('/login') || path.includes('/i/flow/login')) {
    return { reason: 'logged_out', message: 'X session is logged out. Please sign in to x.com.' };
  }
  if (path.includes('/account/access') || path.includes('/i/flow/consent')) {
    return {
      reason: 'challenge',
      message: 'X is requesting account verification/challenge. Paused for safety.',
    };
  }

  // Only X's own interface text counts. Posts are left out: builders post about rate limits and
  // identity checks, and one such post used to switch automation off.
  const pageText = pageTextOutsidePosts();
  const challengePhrase = CHALLENGE_PHRASES.find((p) => pageText.includes(p));
  if (challengePhrase) {
    return {
      reason: 'challenge',
      message: `X verification/CAPTCHA detected ("${challengePhrase}"). Paused for safety.`,
    };
  }

  const limitPhrase = RATE_LIMIT_PHRASES.find((p) => pageText.includes(p));
  // "Something went wrong" also shows in sidebar boxes that failed to load; it only matters when
  // the timeline itself shows no posts.
  const timelineFailed =
    pageText.includes('something went wrong. try reloading') &&
    document.querySelectorAll(POST_ARTICLE_SELECTOR).length === 0;
  if (limitPhrase || timelineFailed) {
    return {
      reason: 'rate_limited',
      message: `X rate limit or temporary restriction detected ("${limitPhrase ?? 'something went wrong'}"). Paused.`,
    };
  }

  // Check if a login button is prominently shown and no primary nav exists
  const hasLoginLink = Boolean(document.querySelector('a[data-testid="loginButton"]'));
  const hasAccountSwitcher = Boolean(document.querySelector('[data-testid="SideNav_AccountSwitcher_Button"]'));
  if (hasLoginLink && !hasAccountSwitcher) {
    return { reason: 'logged_out', message: 'Not logged into X. Please sign in to x.com.' };
  }

  return null;
}

export function parseCompactNumber(raw: string | null | undefined): number {
  if (!raw) return 0;
  const cleaned = raw.trim().replace(/,/g, '').toUpperCase();
  if (!cleaned) return 0;
  const match = cleaned.match(/^([\d.]+)\s*([KMB])?$/);
  if (!match) return 0;
  const num = parseFloat(match[1]);
  const suffix = match[2];
  if (suffix === 'K') return Math.round(num * 1000);
  if (suffix === 'M') return Math.round(num * 1_000_000);
  if (suffix === 'B') return Math.round(num * 1_000_000_000);
  return Math.round(num);
}

/** Posts younger than this are left alone, so XRep never replies within moments of a post going up. */
export const MIN_POST_AGE_MS = 5 * 60 * 1000;

export function filterTweet(
  tweet: TweetCandidate,
  filters: TweetFilters,
  excludeTweetIds: Set<string>,
  cooldownHandles: Set<string>,
  nowMs = Date.now(),
): boolean {
  if (!tweet.tweetId || !tweet.text.trim()) return false;
  // Require meaningful substance (at least 25 non-URL chars and 4 words)
  const textWithoutUrls = tweet.text.replace(/https?:\/\/\S+/gi, '').trim();
  if (textWithoutUrls.length < 25 || textWithoutUrls.split(/\s+/).length < 4) return false;
  // Require English / Latin script (reject posts with non-Latin scripts or mostly non-ASCII letters)
  const asciiLetters = (textWithoutUrls.match(/[a-zA-Z]/g) ?? []).length;
  const allLetters = (textWithoutUrls.match(/\p{L}/gu) ?? []).length;
  if (allLetters === 0 || asciiLetters / allLetters < 0.8) return false;
  if (tweet.isPromoted) return false;
  if (filters.skipReplies && tweet.isReply) return false;
  if (excludeTweetIds.has(tweet.tweetId)) return false;
  if (cooldownHandles.has(tweet.authorHandle.toLowerCase())) return false;
  if (tweet.likeCount < filters.minLikes) return false;

  // X labels replies fired off seconds after a stranger posts as "fast reply spam"; let posts settle.
  if (tweet.timestampIso) {
    const postMs = Date.parse(tweet.timestampIso);
    if (!Number.isNaN(postMs) && nowMs - postMs < MIN_POST_AGE_MS) return false;
  }

  if (filters.maxAgeHours > 0) {
    if (!tweet.timestampIso) return false;
    const postMs = Date.parse(tweet.timestampIso);
    if (Number.isNaN(postMs)) return false;
    const ageHours = (nowMs - postMs) / (3600 * 1000);
    if (ageHours > filters.maxAgeHours) return false;
  }

  const searchable = `${tweet.text} ${tweet.authorHandle} ${tweet.authorName}`.toLowerCase();
  for (const word of filters.blockedWords) {
    const w = word.trim().toLowerCase();
    if (w && searchable.includes(w)) return false;
  }

  return true;
}

function extractTweetFromArticle(article: Element): TweetCandidate | null {
  // Check for promoted/ad indicator
  const isPromoted = Array.from(article.querySelectorAll('span')).some(
    (sp) => sp.textContent?.trim() === 'Ad' || sp.textContent?.trim() === 'Promoted',
  );

  // Status link gives us tweetId and authorHandle
  const statusLink = article.querySelector('a[href*="/status/"]') as HTMLAnchorElement | null;
  if (!statusLink) return null;
  const href = statusLink.getAttribute('href') ?? '';
  const match = href.match(/^\/([^/]+)\/status\/(\d+)/);
  if (!match) return null;

  const authorHandle = match[1];
  const tweetId = match[2];
  const url = `https://x.com/${authorHandle}/status/${tweetId}`;

  const textEl = postTextElement(article);
  const text = textEl?.textContent?.trim() ?? '';
  if (!text) return null;

  const userNameEl = article.querySelector('[data-testid="User-Name"]');
  const authorName = userNameEl?.querySelector('span')?.textContent?.trim() ?? authorHandle;

  // The new layout has no <time>; the post id encodes when it was posted.
  const timeEl = article.querySelector('time');
  const timestampIso = timeEl?.getAttribute('datetime') || timestampFromPostId(tweetId);

  const likeEl = engagementButton(article, 'like');
  const likeCount = likeEl?.hasAttribute('data-engagement-action')
    ? countFromLabel(likeEl.getAttribute('aria-label'))
    : parseCompactNumber(likeEl?.textContent);

  const replyEl = engagementButton(article, 'reply');
  const replyCount = replyEl?.hasAttribute('data-engagement-action')
    ? countFromLabel(replyEl.getAttribute('aria-label'))
    : parseCompactNumber(replyEl?.textContent);

  // On a post's own page the reply box sits inside the post, and its "Replying to @…" line is not
  // part of the post, so leave the composer out when deciding whether this post is itself a reply.
  const isReply = textWithoutComposer(article).includes('Replying to @');

  return {
    tweetId,
    authorHandle,
    authorName,
    text,
    timestampIso,
    likeCount,
    replyCount,
    isPromoted,
    isReply,
    url,
  };
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/** Scroll-and-read rounds per scan, and how many eligible posts end a scan early. */
const SCAN_ROUNDS = 6;
const SCAN_TARGET_CANDIDATES = 5;
/** 600 ms polls to wait for X to render the first posts after the page opens (25 × 600 ms = 15 s). */
const TIMELINE_WAIT_POLLS = 25;

export async function scrapeTweets(
  filters: TweetFilters,
  excludeTweetIds: string[],
  cooldownHandles: string[],
): Promise<ScanResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  // Wait for timeline articles to render; X can take several seconds, longer in a background tab.
  for (let i = 0; i < TIMELINE_WAIT_POLLS; i++) {
    if (document.querySelectorAll(POST_ARTICLE_SELECTOR).length > 0) break;
    await sleep(600);
  }
  if (document.querySelectorAll(POST_ARTICLE_SELECTOR).length === 0) {
    return {
      ok: true,
      tweets: [],
      diagnostics: `X showed no posts on ${location.pathname} after ${Math.round((TIMELINE_WAIT_POLLS * 600) / 1000)}s. Is the timeline loading in that tab?`,
    };
  }

  const excludeSet = new Set(excludeTweetIds);
  const cooldownSet = new Set(cooldownHandles.map((h) => h.toLowerCase()));

  const candidates: TweetCandidate[] = [];
  const seen = new Set<string>();
  let parsedCount = 0;
  let unreadable = 0;
  let replyCount = 0;
  let oldCount = 0;

  // Only a few posts are on screen at once, so read, scroll, and read again until there are enough
  // candidates or the rounds run out. Each round is a gentle, human-paced scroll.
  for (let round = 0; round < SCAN_ROUNDS && candidates.length < SCAN_TARGET_CANDIDATES; round++) {
    for (const article of Array.from(document.querySelectorAll(POST_ARTICLE_SELECTOR))) {
      const parsed = extractTweetFromArticle(article);
      if (!parsed) {
        unreadable += 1;
        continue;
      }
      if (seen.has(parsed.tweetId)) continue;
      seen.add(parsed.tweetId);
      parsedCount += 1;

      if (filters.skipReplies && parsed.isReply) replyCount += 1;
      if (filters.maxAgeHours > 0 && parsed.timestampIso) {
        const ageHours = (Date.now() - Date.parse(parsed.timestampIso)) / (3600 * 1000);
        if (ageHours > filters.maxAgeHours) oldCount += 1;
      }

      if (filterTweet(parsed, filters, excludeSet, cooldownSet)) {
        const knownFollowers = interceptedFollowersByHandle.get(parsed.authorHandle.toLowerCase());
        if (typeof knownFollowers === 'number') {
          parsed.authorFollowers = knownFollowers;
        }
        candidates.push(parsed);
      }
    }
    window.scrollBy({ top: 700 + Math.random() * 500, behavior: 'smooth' });
    await sleep(1200 + Math.random() * 800);
  }

  const unreadableNote = parsedCount === 0 && unreadable > 0 ? ` ${unreadable} post cards could not be read (X page layout changed?).` : '';
  const diagnostics = `Saw ${parsedCount} posts: ${replyCount} replies (skipped), ${oldCount} older than ${filters.maxAgeHours}h, ${candidates.length} eligible.${unreadableNote}`;
  return { ok: true, tweets: candidates, diagnostics };
}

export async function scrapeMentions(
  excludeTweetIds: string[],
  maxAgeHours: number,
): Promise<ScanResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  for (let i = 0; i < 6; i++) {
    if (document.querySelectorAll(POST_ARTICLE_SELECTOR).length > 0) break;
    await sleep(600);
  }

  const articles = Array.from(document.querySelectorAll(POST_ARTICLE_SELECTOR));
  const excludeSet = new Set(excludeTweetIds);
  const candidates: TweetCandidate[] = [];
  const seen = new Set<string>();
  const nowMs = Date.now();
  const ageLimit = Math.max(maxAgeHours, 48);

  for (const article of articles) {
    const parsed = extractTweetFromArticle(article);
    if (!parsed || seen.has(parsed.tweetId) || excludeSet.has(parsed.tweetId)) continue;
    if (parsed.isPromoted) continue;

    // Allow shorter replies on your own posts (>= 10 non-URL chars, >= 2 words), English-only
    const textWithoutUrls = parsed.text.replace(/https?:\/\/\S+/gi, '').trim();
    if (textWithoutUrls.length < 10 || textWithoutUrls.split(/\s+/).length < 2) continue;
    const asciiLetters = (textWithoutUrls.match(/[a-zA-Z]/g) ?? []).length;
    const allLetters = (textWithoutUrls.match(/\p{L}/gu) ?? []).length;
    if (allLetters === 0 || asciiLetters / allLetters < 0.75) continue;

    if (parsed.timestampIso) {
      const postMs = Date.parse(parsed.timestampIso);
      if (!Number.isNaN(postMs) && (nowMs - postMs) / 3600000 > ageLimit) continue;
    }

    seen.add(parsed.tweetId);
    candidates.push(parsed);
  }

  return { ok: true, tweets: candidates };
}

export async function scrapeFollowerCount(handle: string): Promise<FollowerCountResult> {
  const start = Date.now();
  const lower = handle.toLowerCase();
  while (Date.now() - start < 6000) {
    const links = Array.from(
      document.querySelectorAll('a[href$="/verified_followers"], a[href$="/followers"]'),
    ) as HTMLAnchorElement[];
    const match = links.find((a) => (a.getAttribute('href') ?? '').toLowerCase().includes(`/${lower}/`));
    if (match) {
      const text = match.textContent ?? '';
      const numMatch = text.match(/([\d.,]+\s*[KMB]?)\s*Followers/i);
      if (numMatch) {
        return { ok: true, followers: parseCompactNumber(numMatch[1]) };
      }
    }
    await sleep(350);
  }
  return { ok: false, message: `Could not read follower count for @${handle}` };
}

export async function scrapeFollowersList(maxFollowersToScan = 1500): Promise<FollowerScanResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  for (let i = 0; i < 6; i++) {
    if (document.querySelectorAll('[data-testid="UserCell"]').length > 0) break;
    await sleep(600);
  }

  const seen = new Map<string, string>();
  let stagnantScrolls = 0;
  let complete = false;

  for (let step = 0; step < 80; step++) {
    const stepIssue = detectPageIssue();
    if (stepIssue) {
      return { ok: false, reason: stepIssue.reason, message: stepIssue.message };
    }

    const beforeCount = seen.size;
    // 1. Pull any handles captured passively from X's GraphQL Followers responses (immune to virtualization)
    for (const [key, handle] of interceptedFollowerList.entries()) {
      if (!seen.has(key)) {
        seen.set(key, handle);
      }
    }
    // 2. Also scrape visible DOM UserCell nodes as fallback
    const cells = Array.from(document.querySelectorAll('[data-testid="UserCell"]'));
    for (const cell of cells) {
      const links = Array.from(cell.querySelectorAll('a[href^="/"]')) as HTMLAnchorElement[];
      for (const link of links) {
        const href = link.getAttribute('href') ?? '';
        const match = href.match(/^\/([A-Za-z0-9_]{1,15})$/);
        if (match) {
          const handle = match[1];
          const key = handle.toLowerCase();
          if (!seen.has(key)) {
            seen.set(key, handle);
          }
          break;
        }
      }
    }

    if (seen.size >= maxFollowersToScan) {
      complete = false;
      break;
    }

    if (seen.size === beforeCount) {
      stagnantScrolls += 1;
      if (stagnantScrolls >= 3) {
        complete = true;
        break;
      }
    } else {
      stagnantScrolls = 0;
    }

    window.scrollBy({ top: 500 + Math.random() * 250, behavior: 'smooth' });
    await sleep(900 + Math.random() * 600);
  }

  return {
    ok: true,
    handles: Array.from(seen.values()),
    complete,
  };
}
