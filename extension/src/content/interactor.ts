import type { FollowBackResult, PostResult, TypingSpeedRange } from '../shared/types';
import { detectPageIssue } from './scraper';

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function randomBetween(min: number, max: number): number {
  return Math.floor(Math.random() * (max - min + 1)) + min;
}

function findReplyEditor(): HTMLElement | null {
  const selectors = [
    '[role="dialog"] [data-testid="tweetTextarea_0"]',
    '[role="dialog"] [role="textbox"][contenteditable="true"]',
    '[data-testid="tweetTextarea_0"]',
    '[data-testid="tweetTextarea_0RichTextInputContainer"] [contenteditable="true"]',
  ];
  for (const sel of selectors) {
    const el = document.querySelector(sel) as HTMLElement | null;
    if (el) {
      return (el.matches('[contenteditable="true"]')
        ? el
        : el.querySelector('[contenteditable="true"]') ?? el) as HTMLElement;
    }
  }
  return null;
}

async function waitForReplyEditor(timeoutMs = 9000): Promise<HTMLElement | null> {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const el = findReplyEditor();
    if (el) return el;
    await sleep(250);
  }
  return null;
}

function simulateClick(el: HTMLElement): void {
  const opts: MouseEventInit = { bubbles: true, cancelable: true };
  el.dispatchEvent(new PointerEvent('pointerdown', opts));
  el.dispatchEvent(new MouseEvent('mousedown', opts));
  el.dispatchEvent(new PointerEvent('pointerup', opts));
  el.dispatchEvent(new MouseEvent('mouseup', opts));
  el.click();
}

async function typeHumanLike(editor: HTMLElement, text: string, _speed: TypingSpeedRange): Promise<void> {
  simulateClick(editor);
  editor.focus();
  await sleep(randomBetween(300, 600));

  // Clear any stray draft text first
  const sel = window.getSelection();
  if (sel && editor.textContent?.trim()) {
    const range = document.createRange();
    range.selectNodeContents(editor);
    sel.removeAllRanges();
    sel.addRange(range);
  }

  // Insert via a single ClipboardEvent('paste') ONLY—Draft.js handles paste cleanly as 1x,
  // whereas execCommand('insertText') can be applied twice by Chrome + Draft.js.
  const dt = new DataTransfer();
  dt.setData('text/plain', text);
  const pasteEvt = new ClipboardEvent('paste', {
    bubbles: true,
    cancelable: true,
    clipboardData: dt,
  });
  editor.dispatchEvent(pasteEvt);

  await sleep(randomBetween(700, 1400));
}

export async function postReply(
  tweetId: string,
  replyText: string,
  typingSpeed: TypingSpeedRange,
  dryRun: boolean,
): Promise<PostResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  // Wait up to 8s for target tweet article to render (especially after navigating to /status/...)
  let targetArticle: Element | undefined;
  const findStart = Date.now();
  while (Date.now() - findStart < 8000) {
    const articles = Array.from(document.querySelectorAll('article[data-testid="tweet"]'));
    targetArticle = articles.find((a) => Boolean(a.querySelector(`a[href*="/status/${tweetId}"]`)));
    if (targetArticle) break;
    await sleep(350);
  }

  if (!targetArticle) {
    return { ok: false, reason: 'not_found', message: `Tweet ${tweetId} not visible in DOM.` };
  }

  targetArticle.scrollIntoView({ behavior: 'auto', block: 'center' });
  const isStatusPage = window.location.pathname.includes(`/status/${tweetId}`);
  // Simulate natural reading time before clicking/typing
  await sleep(isStatusPage ? randomBetween(2000, 3800) : randomBetween(2500, 4200));

  let editor = isStatusPage ? findReplyEditor() : null;

  if (!editor && isStatusPage) {
    const label = document.querySelector('[data-testid="tweetTextarea_0_label"]') as HTMLElement | null;
    if (label) {
      simulateClick(label);
      editor = await waitForReplyEditor(4000);
    }
  }

  if (!editor) {
    const replyBtn = targetArticle.querySelector('[data-testid="reply"]') as HTMLElement | null;
    if (!replyBtn) {
      return { ok: false, reason: 'error', message: 'Reply button not found on tweet.' };
    }
    simulateClick(replyBtn);
    editor = await waitForReplyEditor(7000);
  }

  if (!editor) {
    return { ok: false, reason: 'error', message: 'Reply composer did not open.' };
  }

  await typeHumanLike(editor, replyText, typingSpeed);
  await sleep(randomBetween(1200, 2400));

  const actualLen = (editor.textContent ?? '').trim().length;
  if (actualLen > replyText.length + 15 || actualLen > 280) {
    return {
      ok: false,
      reason: 'error',
      message: `Aborted: editor text length (${actualLen}) did not match reply (${replyText.length}).`,
    };
  }

  if (dryRun) {
    // Close composer without sending
    document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
    return { ok: true };
  }

  // Wait briefly for Draft.js to enable the visible Send button
  let sendBtn: HTMLButtonElement | null = null;
  const btnStart = Date.now();
  while (Date.now() - btnStart < 3500) {
    const candidates = Array.from(
      document.querySelectorAll('[data-testid="tweetButtonInline"], [data-testid="tweetButton"]'),
    ) as HTMLButtonElement[];
    sendBtn =
      candidates.find((b) => !b.disabled && b.getAttribute('aria-disabled') !== 'true' && b.offsetParent !== null) ??
      null;
    if (sendBtn) break;
    await sleep(250);
  }

  if (!sendBtn) {
    return { ok: false, reason: 'error', message: 'Send Reply button not found or disabled.' };
  }

  simulateClick(sendBtn);
  await sleep(randomBetween(1800, 3000));

  // Check for error or rate-limit toast
  const toast = document.querySelector('[data-testid="toast"]')?.textContent?.toLowerCase() ?? '';
  if (toast) {
    if (toast.includes('limit') || toast.includes('automated') || toast.includes('unable')) {
      return { ok: false, reason: 'rate_limited', message: `X toast: ${toast}` };
    }
    if (toast.includes('error') || toast.includes('failed')) {
      return { ok: false, reason: 'error', message: `X toast: ${toast}` };
    }
  }

  const postIssue = detectPageIssue();
  if (postIssue) {
    return { ok: false, reason: postIssue.reason, message: postIssue.message };
  }

  return { ok: true };
}

export async function publishStandalonePost(
  postText: string,
  typingSpeed: TypingSpeedRange,
  dryRun: boolean,
): Promise<PostResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  const editor = await waitForReplyEditor(9000);
  if (!editor) {
    return { ok: false, reason: 'error', message: 'Post composer did not open on x.com/compose/post.' };
  }

  await typeHumanLike(editor, postText, typingSpeed);
  await sleep(randomBetween(1200, 2400));

  const actualLen = (editor.textContent ?? '').trim().length;
  if (actualLen > postText.length + 15 || actualLen > 280) {
    return {
      ok: false,
      reason: 'error',
      message: `Aborted: editor text length (${actualLen}) did not match post (${postText.length}).`,
    };
  }

  if (dryRun) {
    return { ok: true };
  }

  let sendBtn: HTMLButtonElement | null = null;
  const btnStart = Date.now();
  while (Date.now() - btnStart < 4000) {
    const candidates = Array.from(
      document.querySelectorAll('[data-testid="tweetButton"], [data-testid="tweetButtonInline"]'),
    ) as HTMLButtonElement[];
    sendBtn =
      candidates.find((b) => !b.disabled && b.getAttribute('aria-disabled') !== 'true' && b.offsetParent !== null) ??
      null;
    if (sendBtn) break;
    await sleep(250);
  }

  if (!sendBtn) {
    return { ok: false, reason: 'error', message: 'Post button not found or disabled.' };
  }

  simulateClick(sendBtn);
  await sleep(randomBetween(1800, 3000));

  const toast = document.querySelector('[data-testid="toast"]')?.textContent?.toLowerCase() ?? '';
  if (toast) {
    if (toast.includes('limit') || toast.includes('automated') || toast.includes('unable')) {
      return { ok: false, reason: 'rate_limited', message: `X toast: ${toast}` };
    }
    if (toast.includes('error') || toast.includes('failed')) {
      return { ok: false, reason: 'error', message: `X toast: ${toast}` };
    }
  }

  const postIssue = detectPageIssue();
  if (postIssue) {
    return { ok: false, reason: postIssue.reason, message: postIssue.message };
  }

  return { ok: true };
}

export async function followBackFromNotifications(
  maxCount: number,
  dryRun: boolean,
): Promise<FollowBackResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  for (let i = 0; i < 6; i++) {
    if (
      document.querySelectorAll('[data-testid="UserCell"], [data-testid="cellInnerDiv"]').length > 0
    ) {
      break;
    }
    await sleep(600);
  }

  const followedHandles: string[] = [];
  const buttons = Array.from(document.querySelectorAll('button, [role="button"]')) as HTMLElement[];

  for (const btn of buttons) {
    if (followedHandles.length >= maxCount) break;
    const label = (btn.getAttribute('aria-label') || btn.textContent || '').trim();
    if (!/^Follow(\s+back)?(\s+@|$)/i.test(label) || /following|unfollow/i.test(label)) {
      continue;
    }
    if (btn.offsetParent === null) continue;

    const container = btn.closest('[data-testid="UserCell"], [data-testid="cellInnerDiv"], article');
    const handleMatch =
      label.match(/@([A-Za-z0-9_]+)/) ??
      container?.textContent?.match(/@([A-Za-z0-9_]+)/);
    const handle = handleMatch ? handleMatch[1] : 'user';

    if (!dryRun) {
      simulateClick(btn);
      await sleep(randomBetween(1500, 2800));

      const toast = document.querySelector('[data-testid="toast"]')?.textContent?.toLowerCase() ?? '';
      if (toast.includes('limit') || toast.includes('unable to follow') || toast.includes('automated')) {
        return { ok: false, reason: 'rate_limited', message: `X toast: ${toast}` };
      }
    }

    followedHandles.push(handle);
  }

  return { ok: true, followedHandles };
}

export async function followAuthorOnPage(handle: string, dryRun: boolean): Promise<PostResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }
  if (dryRun) return { ok: true };

  const buttons = Array.from(document.querySelectorAll('button, [role="button"]')) as HTMLElement[];
  const lower = handle.toLowerCase();
  const target = buttons.find((btn) => {
    if (btn.offsetParent === null) return false;
    const label = (btn.getAttribute('aria-label') || btn.textContent || '').trim();
    if (/following|unfollow|pending/i.test(label)) return false;
    if (label.toLowerCase() === `follow @${lower}`) return true;
    return /^Follow(\s+back)?$/i.test(label);
  });

  if (!target) {
    return { ok: true }; // Already following or button not present
  }

  simulateClick(target);
  await sleep(randomBetween(1200, 2200));

  const toast = document.querySelector('[data-testid="toast"]')?.textContent?.toLowerCase() ?? '';
  if (toast.includes('limit') || toast.includes('unable to follow') || toast.includes('automated')) {
    return { ok: false, reason: 'rate_limited', message: `X toast: ${toast}` };
  }
  return { ok: true };
}
