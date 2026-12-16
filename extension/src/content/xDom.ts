/**
 * How to find things on x.com. X's Dec 2026 layout dropped every data-testid, so each helper tries
 * the old test id first and then the new layout:
 *   post        → plain <article>
 *   post text   → the [lang] block inside the article
 *   time        → no <time> element; the post id encodes it (X "snowflake" ids)
 *   counts      → [data-engagement-action=reply|like] with aria-label "6 Replies. Reply"
 *   reply box   → [data-composer] wrapping a <textarea> ("Post your reply")
 */

/** Every post card on the page, old or new layout. */
export const POST_ARTICLE_SELECTOR = 'article';

/** X snowflake ids carry the creation time: milliseconds since X's epoch, shifted left 22 bits. */
const X_EPOCH_MS = 1288834974657n;

export function timestampFromPostId(postId: string): string {
  if (!/^\d{15,20}$/.test(postId)) return '';
  try {
    const ms = Number((BigInt(postId) >> 22n) + X_EPOCH_MS);
    return new Date(ms).toISOString();
  } catch {
    return '';
  }
}

function insideComposer(el: Element): boolean {
  return el.closest('[data-composer], textarea, [contenteditable="true"]') !== null;
}

/** The element holding the post's own text, never the reply box. */
export function postTextElement(root: ParentNode): HTMLElement | null {
  const old = root.querySelector<HTMLElement>('[data-testid="tweetText"]');
  if (old) return old;
  return Array.from(root.querySelectorAll<HTMLElement>('[lang]')).find((el) => !insideComposer(el)) ?? null;
}

/** The article's text without any reply box inside it (on a post page the composer sits inside the post). */
export function textWithoutComposer(article: Element): string {
  const clone = article.cloneNode(true) as Element;
  clone.querySelectorAll('[data-composer]').forEach((n) => n.remove());
  return clone.textContent ?? '';
}

/** The number in an engagement button's label, e.g. "6 Replies. Reply" → 6, "1.2K Likes. Like" → 1200. */
export function countFromLabel(label: string | null | undefined): number {
  const m = (label ?? '').match(/([\d.,]+)\s*([KkMm]?)/);
  if (!m) return 0;
  const base = Number(m[1].replace(/,/g, ''));
  if (Number.isNaN(base)) return 0;
  const mult = m[2].toLowerCase() === 'k' ? 1_000 : m[2].toLowerCase() === 'm' ? 1_000_000 : 1;
  return Math.round(base * mult);
}

export function engagementButton(article: ParentNode, action: 'reply' | 'like'): HTMLElement | null {
  return (
    article.querySelector<HTMLElement>(`[data-testid="${action}"]`) ??
    article.querySelector<HTMLElement>(`[data-engagement-action="${action}"]`)
  );
}

/** The open reply box: X's new textarea composer, or the old contenteditable editor. */
export function findComposerBox(doc: Document = document): HTMLElement | null {
  const textareas = Array.from(doc.querySelectorAll<HTMLTextAreaElement>('textarea'));
  const label = (t: HTMLTextAreaElement): string =>
    `${t.getAttribute('placeholder') ?? ''} ${t.getAttribute('aria-label') ?? ''}`;
  const isNewPost = (t: HTMLTextAreaElement): boolean => /what.?s happening/i.test(label(t));
  const onPostPage = /\/status\/\d+/.test(doc.location?.pathname ?? '');
  return (
    textareas.find((t) => /reply/i.test(label(t))) ??
    textareas.find((t) => t.closest('[role="dialog"]') !== null) ??
    // On a post's page, the composer under the post is the reply box whatever its label says.
    (onPostPage ? textareas.find((t) => t.closest('[data-composer]') !== null && !isNewPost(t)) : undefined) ??
    null
  );
}

/** The new-post box: the compose dialog's textarea, or the "What's happening?" box. */
export function findNewPostBox(doc: Document = document): HTMLElement | null {
  const textareas = Array.from(doc.querySelectorAll<HTMLTextAreaElement>('textarea'));
  const label = (t: HTMLTextAreaElement): string =>
    `${t.getAttribute('placeholder') ?? ''} ${t.getAttribute('aria-label') ?? ''}`;
  return (
    textareas.find((t) => t.closest('[role="dialog"]') !== null && !/reply/i.test(label(t))) ??
    textareas.find((t) => /what.?s happening/i.test(label(t))) ??
    null
  );
}

/**
 * True when `button` sits in the same small block as a link to @handle's profile, so a Follow
 * button is that person's and not someone's in "Who to follow". Climbs at most `maxDepth` levels
 * and stops at a block that holds more than one Follow button.
 */
export function isFollowButtonFor(button: Element, handle: string, maxDepth = 6): boolean {
  const target = `/${handle.replace(/^@/, '').toLowerCase()}`;
  let node: Element | null = button.parentElement;
  for (let depth = 0; node && depth < maxDepth; depth++, node = node.parentElement) {
    const follows = Array.from(node.querySelectorAll('button, [role="button"]')).filter((b) =>
      /^follow/i.test((b.getAttribute('aria-label') || b.textContent || '').trim()),
    );
    if (follows.length > 1) return false;
    const links = Array.from(node.querySelectorAll('a[href]')).map((a) => (a.getAttribute('href') ?? '').toLowerCase());
    if (links.includes(target)) return true;
  }
  return false;
}

/** A short description of the page's text boxes, for failure messages. */
export function describeTextBoxes(doc: Document = document): string {
  const boxes = Array.from(doc.querySelectorAll<HTMLElement>('textarea, [contenteditable="true"]')).map((el) => {
    const label = el.getAttribute('placeholder') || el.getAttribute('aria-label') || '(no label)';
    return `${el.tagName.toLowerCase()} "${label.slice(0, 30)}"${el.closest('[data-composer]') ? ' in composer' : ''}`;
  });
  return boxes.length ? boxes.join(', ') : 'none';
}

const isEnabled = (b: HTMLButtonElement): boolean => !b.disabled && b.getAttribute('aria-disabled') !== 'true';

/** The Reply/Post button of the composer that holds `box`, enabled or not. */
export function findComposerButton(box: HTMLElement): HTMLButtonElement | null {
  const old = Array.from(
    box.ownerDocument.querySelectorAll<HTMLButtonElement>('[data-testid="tweetButtonInline"], [data-testid="tweetButton"]'),
  );
  if (old.length > 0) return old.find(isEnabled) ?? old[0];
  // Walk up from the box to the nearest container that has a button labelled exactly Reply or Post.
  for (let node: HTMLElement | null = box.parentElement; node; node = node.parentElement) {
    const button = Array.from(node.querySelectorAll<HTMLButtonElement>('button')).find((b) =>
      /^(reply|post)$/i.test((b.textContent ?? '').trim()),
    );
    if (button) return button;
    if (node.tagName === 'ARTICLE' || node.getAttribute('role') === 'dialog') break;
  }
  return null;
}

/** The enabled Reply/Post button of the composer that holds `box`, or null while it is disabled. */
export function findSendButton(box: HTMLElement): HTMLButtonElement | null {
  const button = findComposerButton(box);
  return button && isEnabled(button) ? button : null;
}

/** The author handle and post id of an article, from its first link to a post. */
function articleIdentity(article: Element): { handle: string; id: bigint } | null {
  for (const a of Array.from(article.querySelectorAll('a[href*="/status/"]'))) {
    const m = (a.getAttribute('href') ?? '').match(/^\/([^/]+)\/status\/(\d+)$/);
    if (m) return { handle: m[1].toLowerCase(), id: BigInt(m[2]) };
  }
  return null;
}

/**
 * What the page shows about the owner's replies under a post: whether one is there, and whether
 * the post's author has posted again after the owner's latest reply (their response).
 * Post ids grow over time, so a larger id is a later post.
 */
export function replyThreadState(
  doc: Document,
  postId: string,
  postAuthor: string,
  ownHandle: string,
): { mineOnPage: boolean; authorAnsweredAfterMine: boolean } {
  const own = ownHandle.toLowerCase();
  const author = postAuthor.replace(/^@/, '').toLowerCase();
  if (!own || !/^\d+$/.test(postId)) return { mineOnPage: false, authorAnsweredAfterMine: false };
  const post = BigInt(postId);
  let latestMine: bigint | null = null;
  const authorIds: bigint[] = [];
  for (const article of Array.from(doc.querySelectorAll(POST_ARTICLE_SELECTOR))) {
    const who = articleIdentity(article);
    if (!who || who.id <= post) continue;
    if (who.handle === own && (latestMine === null || who.id > latestMine)) latestMine = who.id;
    if (who.handle === author) authorIds.push(who.id);
  }
  if (latestMine === null) return { mineOnPage: false, authorAnsweredAfterMine: false };
  const mine = latestMine;
  return { mineOnPage: true, authorAnsweredAfterMine: authorIds.some((id) => id > mine) };
}

/** Text currently in a reply box. */
export function composerText(box: HTMLElement): string {
  return box instanceof HTMLTextAreaElement ? box.value : (box.textContent ?? '');
}

/** Sets a React-controlled textarea's value so React (and X's Reply button) see the change. */
export function setTextareaValue(box: HTMLTextAreaElement, text: string): void {
  box.focus();
  const setter = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value')?.set;
  if (setter) setter.call(box, text);
  else box.value = text;
  box.dispatchEvent(new Event('input', { bubbles: true }));
  box.dispatchEvent(new Event('change', { bubbles: true }));
}
