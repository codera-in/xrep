import type { FollowBackResult, PostResult, TypingSpeedRange } from '../shared/types';
import { typeLikeAPerson } from './humanTyping';
import { detectPageIssue, pageTextOutsidePosts } from './scraper';
import {
  POST_ARTICLE_SELECTOR,
  composerText,
  describeTextBoxes,
  engagementButton,
  findComposerBox,
  findNewPostBox,
  findSendButton,
  isFollowButtonFor,
  setTextareaValue,
} from './xDom';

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
  // X's newer layout: a plain textarea inside [data-composer].
  return findComposerBox(document);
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

async function typeHumanLike(editor: HTMLElement, text: string, speed: TypingSpeedRange): Promise<void> {
  simulateClick(editor);
  editor.focus();
  await sleep(randomBetween(300, 600));

  // Type in short bursts at the owner's typing speed. If the editor ends up with anything else,
  // fall through and replace it in one go, so no reply is ever sent garbled.
  if (speed.maxMs > 0 && (await typeLikeAPerson(editor, text, speed, 'paste', sleep))) {
    await sleep(randomBetween(700, 1400));
    return;
  }

  if (editor instanceof HTMLTextAreaElement) {
    setTextareaValue(editor, text);
    await sleep(randomBetween(700, 1400));
    return;
  }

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

/** Start of the failure message when no reply box appears; the background then tries the intent page. */
export const COMPOSER_DID_NOT_OPEN = 'Reply composer did not open';

/**
 * Sends a reply from X's compose page (x.com/intent/post?in_reply_to=…&text=…). That page is
 * only a composer, already set up as a reply and usually prefilled, so it does not depend on the
 * reply box under the post, which X does not always draw in a background tab.
 */
export async function postReplyFromComposePage(replyText: string, dryRun: boolean): Promise<PostResult> {
  const issue = detectPageIssue();
  if (issue) return { ok: false, reason: issue.reason, message: issue.message };

  let box: HTMLElement | null = null;
  for (const start = Date.now(); !box && Date.now() - start < 10000; ) {
    box =
      findComposerBox(document) ??
      findNewPostBox(document) ??
      document.querySelector<HTMLElement>('textarea') ??
      findReplyEditor();
    if (!box) await sleep(300);
  }
  if (!box) {
    return {
      ok: false,
      reason: 'error',
      message: `Compose page showed no text box (page ${document.visibilityState}; text boxes: ${describeTextBoxes(document)}).`,
    };
  }

  await sleep(randomBetween(1200, 2400));
  // The text parameter usually prefills the box; type it only when it did not.
  if (composerText(box).trim() !== replyText.trim()) {
    await typeHumanLike(box, replyText, { minMs: 0, maxMs: 0 });
  }
  const actualLen = composerText(box).trim().length;
  if (actualLen === 0 || actualLen > replyText.length + 15 || actualLen > 280) {
    return {
      ok: false,
      reason: 'error',
      message: `Aborted: compose box text length (${actualLen}) did not match reply (${replyText.length}).`,
    };
  }
  if (dryRun) return { ok: true };

  let sendBtn: HTMLButtonElement | null = null;
  for (const start = Date.now(); !sendBtn && Date.now() - start < 4000; ) {
    sendBtn = findSendButton(box);
    if (!sendBtn) await sleep(250);
  }
  if (!sendBtn) return { ok: false, reason: 'error', message: 'Reply/Post button not found or disabled on the compose page.' };

  simulateClick(sendBtn);
  await sleep(randomBetween(1800, 3000));
  const postIssue = detectPageIssue();
  if (postIssue) return { ok: false, reason: postIssue.reason, message: postIssue.message };
  return { ok: true };
}

/**
 * How long XRep stays on a post, reading it, before it starts a reply, in ms. X labels replies
 * fired off within seconds under strangers' posts as "fast reply spam".
 */
export const READ_BEFORE_REPLY_MS: [number, number] = [8000, 20000];

export async function postReply(
  tweetId: string,
  replyText: string,
  typingSpeed: TypingSpeedRange,
  dryRun: boolean,
  readMs: [number, number] = READ_BEFORE_REPLY_MS,
): Promise<PostResult> {
  const issue = detectPageIssue();
  if (issue) {
    return { ok: false, reason: issue.reason, message: issue.message };
  }

  // Wait up to 8s for target tweet article to render (especially after navigating to /status/...)
  let targetArticle: Element | undefined;
  const findStart = Date.now();
  while (Date.now() - findStart < 8000) {
    const articles = Array.from(document.querySelectorAll(POST_ARTICLE_SELECTOR));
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
  await sleep(randomBetween(readMs[0], readMs[1]));

  // On the post's page the reply box renders after the post; give it time to appear.
  let editor = isStatusPage ? await waitForReplyEditor(6000) : null;

  if (!editor && isStatusPage) {
    const label = document.querySelector('[data-testid="tweetTextarea_0_label"]') as HTMLElement | null;
    if (label) {
      simulateClick(label);
      editor = await waitForReplyEditor(4000);
    }
  }

  if (!editor) {
    const replyControl = engagementButton(targetArticle, 'reply');
    if (!replyControl) {
      return { ok: false, reason: 'error', message: 'Reply button not found on tweet.' };
    }
    // The new layout marks a wrapper with data-engagement-action; the click must reach the real button.
    const replyBtn =
      (replyControl.matches('button, [role="button"]')
        ? replyControl
        : replyControl.querySelector<HTMLElement>('button, [role="button"]')) ?? replyControl;
    simulateClick(replyBtn);
    editor = await waitForReplyEditor(7000);
  }

  if (!editor) {
    // Posts can limit who replies ("Who can reply?"); X then shows no reply box at all.
    const limited = /can reply|who can reply|replies are limited|turned off replies/i.test(
      pageTextOutsidePosts(document),
    );
    return {
      ok: false,
      reason: 'error',
      message: limited
        ? 'Replies are limited on this post, so XRep skipped it.'
        : `${COMPOSER_DID_NOT_OPEN} (${isStatusPage ? 'post page' : 'timeline'}; page ${document.visibilityState}; text boxes: ${describeTextBoxes(document)}).`,
    };
  }

  await typeHumanLike(editor, replyText, typingSpeed);
  await sleep(randomBetween(1200, 2400));

  const actualLen = composerText(editor).trim().length;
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
    // The Reply button of this composer: old test ids, or the new layout's button labelled "Reply".
    sendBtn = findSendButton(editor);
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

  let editor: HTMLElement | null = null;
  for (const start = Date.now(); !editor && Date.now() - start < 9000; ) {
    editor = findNewPostBox(document) ?? findReplyEditor();
    if (!editor) await sleep(250);
  }
  if (!editor) {
    return {
      ok: false,
      reason: 'error',
      message: `Post composer did not open on x.com/compose/post (text boxes: ${describeTextBoxes(document)}).`,
    };
  }

  await typeHumanLike(editor, postText, typingSpeed);
  await sleep(randomBetween(1200, 2400));

  const actualLen = composerText(editor).trim().length;
  // No 280 cap here: the owner's account has Premium and approved posts run longer. Without
  // Premium, X disables the Post button and the step fails as "Post button not found".
  if (actualLen > postText.length + 15) {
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
    sendBtn = findSendButton(editor);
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
    // Only "Follow back": X shows it only for people who follow the owner. A plain "Follow" can be
    // a "Who to follow" suggestion and must never be clicked here.
    if (!/^Follow back(\s+@|$)/i.test(label) || /following|unfollow/i.test(label)) {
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
    // A bare "Follow" must belong to this author, never a "Who to follow" suggestion.
    return /^Follow(\s+back)?$/i.test(label) && isFollowButtonFor(btn, lower);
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
