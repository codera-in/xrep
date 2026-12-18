import type { BookmarkPayload, BookmarkSyncResult } from '../shared/types';
import { detectPageIssue } from './scraper';

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function randomDelay(minMs: number, maxMs: number): number {
  return Math.floor(minMs + Math.random() * (maxMs - minMs));
}

export function extractExternalLinks(container: Element, ownHost: string): string[] {
  const seen = new Set<string>();
  const links: string[] = [];
  for (const a of Array.from(container.querySelectorAll('a[href]'))) {
    const rawHref = a.getAttribute('href') || '';
    if (!rawHref.startsWith('http://') && !rawHref.startsWith('https://')) continue;
    const href = rawHref;
    try {
      const u = new URL(href);
      const host = u.hostname.toLowerCase();
      if (host.includes(ownHost) || host === 't.co') {
        const text = (a.textContent || '').trim();
        if (host === 't.co' && (text.startsWith('http://') || text.startsWith('https://'))) {
          if (!seen.has(text)) {
            seen.add(text);
            links.push(text);
          }
        }
        continue;
      }
      if (!seen.has(href)) {
        seen.add(href);
        links.push(href);
      }
    } catch {
      // ignore invalid URLs
    }
  }
  return links.slice(0, 5);
}

/** The post's own link: the one around its timestamp, else the first link to a status. */
function xStatusHref(article: Element): string {
  const timeLink = article.querySelector('time')?.closest('a[href*="/status/"]');
  const anyLink = Array.from(article.querySelectorAll('a[href*="/status/"]')).find((a) =>
    /\/status\/\d+/.test(a.getAttribute('href') || ''),
  );
  return (timeLink || anyLink)?.getAttribute('href') || '';
}

/** The post's text; X's tweetText block, else its language-tagged text, else an X Article's title. */
function xPostText(article: Element): string {
  const textEl =
    article.querySelector('[data-testid="tweetText"]') ||
    article.querySelector('div[lang]') ||
    article.querySelector('[data-testid*="article" i] [dir="auto"], [data-testid*="card" i] [dir="auto"]');
  return (textEl?.textContent || '').trim();
}

export function extractXBookmarkFromArticle(article: Element): BookmarkPayload | null {
  const href = xStatusHref(article);
  const match = href.match(/\/status\/(\d+)/);
  if (!match?.[1]) return null;
  const postId = match[1];

  const cleanHref = href.replace(/(\/status\/\d+).*/, '$1');
  const postUrl = cleanHref.startsWith('http')
    ? cleanHref
    : `https://x.com${cleanHref.startsWith('/') ? '' : '/'}${cleanHref}`;
  const rawText = xPostText(article);
  if (!rawText) return null;

  const userNameEl = article.querySelector('[data-testid="User-Name"]');
  const rawAuthor = (userNameEl?.textContent || '').trim();
  const handleMatch = rawAuthor.match(/@[A-Za-z0-9_]+/);
  const authorHandle = handleMatch?.[0] || '';
  const authorName = authorHandle
    ? rawAuthor.split(authorHandle)[0].trim() || authorHandle
    : rawAuthor || 'X User';

  const timeEl = article.querySelector('time');
  const savedAt = timeEl?.getAttribute('datetime') || undefined;

  return {
    platform: 'x',
    postId,
    postUrl,
    authorName,
    authorHandle,
    rawText,
    externalLinks: extractExternalLinks(article, 'x.com'),
    savedAt,
  };
}

export function extractLinkedInBookmarkFromElement(el: Element): BookmarkPayload | null {
  const urn =
    el.getAttribute('data-urn') ||
    el.getAttribute('data-chameleon-result-urn') ||
    el.getAttribute('data-id') ||
    el.querySelector('[data-urn]')?.getAttribute('data-urn') ||
    el.querySelector('[data-chameleon-result-urn]')?.getAttribute('data-chameleon-result-urn') ||
    '';

  const postLink =
    (el.querySelector(`${LINKEDIN_POST_LINK}, a[href*="/posts/"]`) as HTMLAnchorElement | null)?.href || '';

  let postId = urn;
  if (!postId && postLink) {
    const m = postLink.match(/(urn:li:[^/?]+|posts\/[^/?]+)/);
    if (m?.[1]) postId = m[1];
  }
  if (!postId) return null;

  const textEl =
    el.querySelector('.feed-shared-update-v2__description, .update-components-text, .entity-result__summary') ||
    el;
  const rawText = (textEl.textContent || '').trim().replace(/\s+/g, ' ');
  if (!rawText) return null;

  const authorEl = el.querySelector(
    '.update-components-actor__name, .feed-shared-actor__name, .entity-result__title-text a',
  );
  const authorName = (authorEl?.textContent || '').trim().replace(/\s+/g, ' ') || 'LinkedIn Member';
  const subEl = el.querySelector('.update-components-actor__description, .entity-result__primary-subtitle');
  const authorHandle = (subEl?.textContent || '').trim().replace(/\s+/g, ' ');

  const postUrl = postLink || (urn ? `https://www.linkedin.com/feed/update/${encodeURIComponent(urn)}/` : 'https://www.linkedin.com/my-items/saved-posts/');

  return {
    platform: 'linkedin',
    postId,
    postUrl,
    authorName,
    authorHandle,
    rawText,
    externalLinks: extractExternalLinks(el, 'linkedin.com'),
  };
}

/** Links to a LinkedIn post; the saved-posts page renames its classes often, its post links stay. */
const LINKEDIN_POST_LINK = 'a[href*="/feed/update/"]';
/** How long the sync waits for the first post to render after the page opens. */
export const SYNC_FIRST_POST_WAIT_MS = 15_000;
const SYNC_POLL_MS = 500;
/** Scroll steps per sync: about a minute at the paced scroll speed, enough for a few hundred saves. */
export const SYNC_MAX_STEPS = 45;

/** One card per LinkedIn saved post: the list item (or result block) around each post link. */
export function findLinkedInCards(root: ParentNode = document): Element[] {
  const cards = new Set<Element>();
  for (const el of Array.from(root.querySelectorAll('[data-urn], [data-chameleon-result-urn]'))) cards.add(el);
  for (const a of Array.from(root.querySelectorAll(LINKEDIN_POST_LINK))) {
    const card = a.closest('li, [data-chameleon-result-urn], [data-urn], .feed-shared-update-v2');
    if (card) cards.add(card);
  }
  // Keep the outermost card so a nested [data-urn] inside a list item is not counted twice.
  // Page order matters: the sync stops at the first post it already has.
  return Array.from(cards)
    .filter((c) => !Array.from(cards).some((o) => o !== c && o.contains(c)))
    .sort((a, b) => (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
}

function findXArticles(root: ParentNode = document): Element[] {
  return Array.from(root.querySelectorAll('article'));
}

export function collectVisibleBookmarks(platform: 'x' | 'linkedin', root: ParentNode = document): BookmarkPayload[] {
  if (platform === 'x') {
    return findXArticles(root).map(extractXBookmarkFromArticle).filter((x): x is BookmarkPayload => Boolean(x));
  }
  const seen = new Set<string>();
  return findLinkedInCards(root)
    .map(extractLinkedInBookmarkFromElement)
    .filter((x): x is BookmarkPayload => {
      if (!x || seen.has(x.postId)) return false;
      seen.add(x.postId);
      return true;
    });
}

/** Waits until the page shows at least one readable post, or the wait runs out. */
async function waitForFirstPost(platform: 'x' | 'linkedin', waitMs: number): Promise<boolean> {
  const until = Date.now() + waitMs;
  while (Date.now() < until) {
    if (collectVisibleBookmarks(platform).length > 0) return true;
    await sleep(SYNC_POLL_MS);
  }
  return collectVisibleBookmarks(platform).length > 0;
}

/** What the page held when the sync found nothing, so the log says why. */
export function describeEmptyPage(platform: 'x' | 'linkedin', root: ParentNode = document): string {
  const path = typeof location !== 'undefined' ? location.pathname : '';
  if (platform === 'x') {
    const arts = findXArticles(root);
    const withLink = arts.filter((a) => /\/status\/\d+/.test(xStatusHref(a))).length;
    const withText = arts.filter((a) => xPostText(a)).length;
    const tab = selectedXTabName(root);
    return `no readable posts on ${path || 'the page'} (${arts.length} post blocks seen, ${withLink} with a post link, ${withText} with text${tab ? `, tab "${tab}"` : ''})`;
  }
  return `no readable posts on ${path || 'the page'} (${findLinkedInCards(root).length} saved-post cards seen)`;
}

function selectedXTabName(root: ParentNode = document): string {
  const tab = root.querySelector('[role="tab"][aria-selected="true"]');
  return (tab?.textContent || '').trim();
}

/**
 * X's History page has Bookmarks and Likes tabs. Selects Bookmarks when another tab is showing.
 * Returns true when it clicked.
 */
export function selectXBookmarksTab(root: ParentNode = document): boolean {
  const tabs = Array.from(root.querySelectorAll('[role="tab"]'));
  const bookmarks = tabs.find((t) => /^\s*bookmarks/i.test(t.textContent || ''));
  if (!bookmarks || bookmarks.getAttribute('aria-selected') === 'true') return false;
  (bookmarks as HTMLElement).click();
  return true;
}

/** LinkedIn's saved posts load older items with a "Show more results" button. Returns true when clicked. */
export function clickLinkedInShowMore(root: ParentNode = document): boolean {
  const btn = Array.from(root.querySelectorAll('button')).find((b) =>
    /show more results|see more results|load more/i.test(b.textContent || ''),
  ) as HTMLButtonElement | undefined;
  if (!btn || btn.disabled) return false;
  btn.click();
  return true;
}

export async function syncBookmarksOnPage(
  platform: 'x' | 'linkedin',
  knownIds: string[],
  maxItems = 60,
  firstPostWaitMs = SYNC_FIRST_POST_WAIT_MS,
): Promise<BookmarkSyncResult> {
  const initialIssue = detectPageIssue();
  if (initialIssue) {
    return { ok: false, reason: initialIssue.reason, message: initialIssue.message };
  }
  if (platform === 'x' && selectXBookmarksTab()) await sleep(1500);
  // The tab may report "loaded" before the bookmarks list draws; scrolling an empty page found nothing.
  if (!(await waitForFirstPost(platform, firstPostWaitMs))) {
    const issue = detectPageIssue();
    if (issue) return { ok: false, reason: issue.reason, message: issue.message };
    return { ok: true, items: [], note: describeEmptyPage(platform) };
  }

  const known = new Set(knownIds);
  const seen = new Set<string>();
  const collected: BookmarkPayload[] = [];
  let staleScrolls = 0;

  // Scrolls past posts it already has: an older save below them would otherwise never be read.
  // Stops at the end of the list (nothing new on the page for 3 scrolls), maxItems, or SYNC_MAX_STEPS.
  const pageSeen = new Set<string>();
  for (let step = 0; step < SYNC_MAX_STEPS; step++) {
    const issue = detectPageIssue();
    if (issue) {
      return { ok: false, reason: issue.reason, message: issue.message };
    }

    const visible = collectVisibleBookmarks(platform);
    let newOnPage = 0;

    for (const item of visible) {
      if (!pageSeen.has(item.postId)) {
        pageSeen.add(item.postId);
        newOnPage += 1;
      }
      if (known.has(item.postId) || seen.has(item.postId)) continue;
      seen.add(item.postId);
      collected.push(item);
      if (collected.length >= maxItems) break;
    }

    if (collected.length >= maxItems) break;
    staleScrolls = newOnPage === 0 ? staleScrolls + 1 : 0;
    if (staleScrolls >= 3) break;

    if (platform === 'linkedin' && clickLinkedInShowMore()) {
      await sleep(randomDelay(1200, 2000));
      continue;
    }
    window.scrollBy({ top: Math.floor(window.innerHeight * 0.8), behavior: 'smooth' });
    await sleep(randomDelay(750, 1350));
  }

  return { ok: true, items: collected };
}

let watcherStarted = false;

export function startBookmarkWatcher(platform: 'x' | 'linkedin'): void {
  if (watcherStarted) return;
  watcherStarted = true;

  document.addEventListener(
    'click',
    (event) => {
      const target = event.target as Element | null;
      if (!target) return;

      if (platform === 'x') {
        const btn = target.closest('[data-testid="bookmark"]');
        if (!btn) return;
        const article = btn.closest('article');
        if (!article) return;
        setTimeout(() => {
          const item = extractXBookmarkFromArticle(article);
          if (item && chrome?.runtime?.id) {
            chrome.runtime.sendMessage({ type: 'BOOKMARKS_CAPTURED', items: [item] }).catch(() => {});
          }
        }, 250);
      } else {
        const btn = target.closest('button[aria-label*="Save" i]');
        if (!btn) return;
        const card = btn.closest('[data-urn], .feed-shared-update-v2');
        if (!card) return;
        setTimeout(() => {
          const item = extractLinkedInBookmarkFromElement(card);
          if (item && chrome?.runtime?.id) {
            chrome.runtime.sendMessage({ type: 'BOOKMARKS_CAPTURED', items: [item] }).catch(() => {});
          }
        }, 250);
      }
    },
    true,
  );
}
