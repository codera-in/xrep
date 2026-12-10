import type { FollowerCountResult, FollowerScanResult, ScanResult, TweetCandidate, TweetFilters } from '../shared/types';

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

  const bodyText = document.body?.innerText?.toLowerCase() ?? '';
  if (
    bodyText.includes('verify your identity') ||
    bodyText.includes('unusual login activity') ||
    bodyText.includes('arkose') ||
    bodyText.includes('confirm you are human')
  ) {
    return {
      reason: 'challenge',
      message: 'X verification/CAPTCHA detected. Paused for safety.',
    };
  }

  if (
    bodyText.includes('rate limit exceeded') ||
    bodyText.includes('you are unable to follow more people') ||
    bodyText.includes('something went wrong. try reloading')
  ) {
    return {
      reason: 'rate_limited',
      message: 'X rate limit or temporary restriction detected. Paused.',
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
  const articleText = article.textContent ?? '';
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

  const textEl = article.querySelector('[data-testid="tweetText"]');
  const text = textEl?.textContent?.trim() ?? '';
  if (!text) return null;

  const userNameEl = article.querySelector('[data-testid="User-Name"]');
  const authorName = userNameEl?.querySelector('span')?.textContent?.trim() ?? authorHandle;

  const timeEl = article.querySelector('time');
  const timestampIso = timeEl?.getAttribute('datetime') ?? '';

  const likeEl = article.querySelector('[data-testid="like"]');
  const likeCount = parseCompactNumber(likeEl?.textContent);

  const replyEl = article.querySelector('[data-testid="reply"]');
  const replyCount = parseCompactNumber(replyEl?.textContent);

  const isReply = articleText.includes('Replying to @');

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

export async function scrapeTweets(
  filters: TweetFilters,
  excludeTweetIds: string[],
  cooldownHandles: string[],
): Promise<ScanResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  // Wait briefly for timeline articles to render, then do a gentle human scroll
  for (let i = 0; i < 6; i++) {
    if (document.querySelectorAll('article[data-testid="tweet"]').length > 0) break;
    await sleep(600);
  }

  window.scrollBy({ top: 350 + Math.random() * 400, behavior: 'smooth' });
  await sleep(1200 + Math.random() * 800);

  const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]'));
  const excludeSet = new Set(excludeTweetIds);
  const cooldownSet = new Set(cooldownHandles.map((h) => h.toLowerCase()));

  const candidates: TweetCandidate[] = [];
  const seen = new Set<string>();

  for (const article of articles) {
    const parsed = extractTweetFromArticle(article);
    if (!parsed || seen.has(parsed.tweetId)) continue;
    seen.add(parsed.tweetId);

    if (filterTweet(parsed, filters, excludeSet, cooldownSet)) {
      const knownFollowers = interceptedFollowersByHandle.get(parsed.authorHandle.toLowerCase());
      if (typeof knownFollowers === 'number') {
        parsed.authorFollowers = knownFollowers;
      }
      candidates.push(parsed);
    }
  }

  return { ok: true, tweets: candidates };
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
    if (document.querySelectorAll('article[data-testid="tweet"]').length > 0) break;
    await sleep(600);
  }

  const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]'));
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
