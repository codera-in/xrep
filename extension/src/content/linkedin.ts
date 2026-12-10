import type { PostResult, ScanResult, TweetCandidate } from '../shared/types';

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export function detectLinkedInIssue(): { reason: 'logged_out' | 'challenge' | 'rate_limited'; message: string } | null {
  const path = window.location.pathname.toLowerCase();
  if (path.includes('/login') || path.includes('/uas/login') || path.includes('/authwall')) {
    return { reason: 'logged_out', message: 'LinkedIn session is logged out. Please sign in.' };
  }
  if (path.includes('/checkpoint/')) {
    return { reason: 'challenge', message: 'LinkedIn security checkpoint detected. Paused for safety.' };
  }
  const bodyText = (document.body?.innerText || document.body?.textContent || '').toLowerCase();
  if (bodyText.includes('let’s do a quick security check') || bodyText.includes('verify your identity')) {
    return { reason: 'challenge', message: 'LinkedIn verification challenge detected. Paused.' };
  }
  return null;
}

function insertTextIntoEditor(editor: HTMLElement, text: string): void {
  editor.focus();
  const paragraphs = text.split('\n').map((line) => {
    const p = document.createElement('p');
    p.textContent = line;
    return p;
  });
  editor.innerHTML = '';
  for (const p of paragraphs) {
    editor.appendChild(p);
  }
  editor.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }));
}

export async function publishLinkedInPost(postText: string, dryRun: boolean): Promise<PostResult> {
  const issue = detectLinkedInIssue();
  if (issue) return { ok: false, reason: issue.reason, message: issue.message };

  let startBtn: HTMLElement | null = null;
  for (let i = 0; i < 10; i++) {
    const buttons = Array.from(document.querySelectorAll('button, [role="button"]')) as HTMLElement[];
    startBtn =
      buttons.find((b) => /start a post/i.test(b.textContent ?? '')) ??
      document.querySelector<HTMLElement>('.share-box-feed-entry__trigger');
    if (startBtn) break;
    await sleep(500);
  }

  if (!startBtn) {
    return { ok: false, reason: 'not_found', message: 'LinkedIn "Start a post" button not found on page.' };
  }

  startBtn.click();
  await sleep(1000);

  let editor: HTMLElement | null = null;
  for (let i = 0; i < 10; i++) {
    editor =
      document.querySelector<HTMLElement>('.share-creation-state__text-editor .ql-editor') ??
      document.querySelector<HTMLElement>('[role="dialog"] [contenteditable="true"]') ??
      document.querySelector<HTMLElement>('.ql-editor[contenteditable="true"]');
    if (editor) break;
    await sleep(400);
  }

  if (!editor) {
    return { ok: false, reason: 'not_found', message: 'LinkedIn post editor modal did not open.' };
  }

  insertTextIntoEditor(editor, postText);
  await sleep(600);

  if (dryRun) {
    return { ok: true };
  }

  const submitBtn =
    document.querySelector<HTMLButtonElement>('button.share-actions__primary-action') ??
    (Array.from(document.querySelectorAll('[role="dialog"] button')).find(
      (b) => /^post$/i.test(b.textContent?.trim() ?? ''),
    ) as HTMLButtonElement | undefined);

  if (!submitBtn || submitBtn.disabled) {
    return { ok: false, reason: 'not_found', message: 'LinkedIn Post submit button not found or disabled.' };
  }

  submitBtn.click();
  await sleep(1200);
  return { ok: true };
}

export async function publishLinkedInComment(commentText: string, dryRun: boolean): Promise<PostResult> {
  const issue = detectLinkedInIssue();
  if (issue) return { ok: false, reason: issue.reason, message: issue.message };

  let editor: HTMLElement | null = null;
  for (let i = 0; i < 8; i++) {
    editor =
      document.querySelector<HTMLElement>('.comments-comment-box__form [contenteditable="true"]') ??
      document.querySelector<HTMLElement>('.ql-editor[contenteditable="true"]');
    if (editor) break;
    await sleep(450);
  }

  if (!editor) {
    return { ok: false, reason: 'not_found', message: 'LinkedIn comment editor not found.' };
  }

  insertTextIntoEditor(editor, commentText);
  await sleep(500);

  if (dryRun) return { ok: true };

  const submitBtn =
    document.querySelector<HTMLButtonElement>('button.comments-comment-box__submit-button') ??
    (Array.from(document.querySelectorAll('.comments-comment-box__form button')).find(
      (b) => /^(post|comment)$/i.test(b.textContent?.trim() ?? ''),
    ) as HTMLButtonElement | undefined);

  if (!submitBtn || submitBtn.disabled) {
    return { ok: false, reason: 'not_found', message: 'LinkedIn comment submit button not found.' };
  }

  submitBtn.click();
  await sleep(1000);
  return { ok: true };
}

export async function scanLinkedInFeed(): Promise<ScanResult> {
  const issue = detectLinkedInIssue();
  if (issue) return { ok: false, reason: issue.reason, message: issue.message };

  const cards = Array.from(
    document.querySelectorAll('.feed-shared-update-v2, [data-urn^="urn:li:activity"]'),
  );
  const tweets: TweetCandidate[] = [];

  for (const card of cards.slice(0, 15)) {
    const rawText = card.textContent ?? '';
    if (rawText.includes('Promoted')) continue;

    const urn = card.getAttribute('data-urn') ?? `li-${tweets.length}`;
    const authorEl = card.querySelector('.update-components-actor__name span[aria-hidden="true"]') ??
      card.querySelector('.update-components-actor__name');
    const authorName = authorEl?.textContent?.trim() ?? 'LinkedIn Member';
    const textEl = card.querySelector('.update-components-text') ?? card.querySelector('.feed-shared-text');
    const text = textEl?.textContent?.trim() ?? '';
    if (text.length < 25) continue;

    tweets.push({
      tweetId: urn,
      authorHandle: authorName.toLowerCase().replace(/[^a-z0-9]+/g, '-'),
      authorName,
      text,
      timestampIso: new Date().toISOString(),
      likeCount: 0,
      replyCount: 0,
      isPromoted: false,
      isReply: false,
      url: `https://www.linkedin.com/feed/update/${encodeURIComponent(urn)}/`,
    });
  }

  return { ok: true, tweets };
}
