// Content-script side of the reply drafter. It reads the page, shows the XRep mark and overlay
// on an open reply or comment box, and types a draft into that box. It never clicks Reply or
// Comment: the owner always sends. Every message to the background goes through chrome.runtime.

import {
  accountsForPlatform,
  decideOnClick,
  decideOnOpen,
  type BudgetAccount,
  type ReplyPlatform,
} from '../shared/replyDrafter';
import type { ReplyDraftResult } from '../background/replyDrafter';
import {
  POST_ARTICLE_SELECTOR,
  composerText,
  findComposerButton,
  postTextElement,
  replyThreadState,
  setTextareaValue,
} from './xDom';

import { typeLikeAPerson } from './humanTyping';

/** The drafter types at the same speed as XRep's default typing setting, in ms per key. */
const DRAFTER_TYPING_SPEED = { minMs: 35, maxMs: 95 };

const PREF_KEY = 'replyDrafter';
const MAX_REMEMBERED_POSTS = 200;
/** How often the XRep mark re-checks where the reply box is, in ms. */
const MARK_TRACK_MS = 400;
/** The mark's width and height in px (matches .mark in STYLE). */
const MARK_SIZE = 26;
/** How long the panel stays open after a successful draft before closing itself, in ms. */
const PANEL_AUTOCLOSE_MS = 2500;
/** 300 ms polls to wait for the post text before drafting (10 × 300 ms = 3 s). */
const POST_TEXT_WAIT_POLLS = 10;

const COMPOSER_SELECTORS: Record<ReplyPlatform, string[]> = {
  x: [
    '[data-testid="tweetTextarea_0"] [contenteditable="true"]',
    '[data-testid="tweetTextarea_0"][contenteditable="true"]',
    // Fallback if X renames the composer's test id: any editable text box in the page's main column or a dialog.
    'main [contenteditable="true"][role="textbox"]',
    '[role="dialog"] [contenteditable="true"][role="textbox"]',
    // X's newer composer (Dec 2026) is a plain textarea with no test id.
    '[role="dialog"] textarea',
    'textarea[placeholder="Post your reply"]',
    'main textarea',
  ],
  linkedin: ['.comments-comment-box__form [contenteditable="true"]', '.comments-comment-box [contenteditable="true"]'],
};

export interface PostContext {
  postText: string;
  authorName: string;
  postUrl: string;
}

export function detectPlatform(hostname: string): ReplyPlatform | null {
  const h = hostname.toLowerCase();
  if (h === 'x.com' || h.endsWith('.x.com') || h === 'twitter.com' || h.endsWith('.twitter.com')) return 'x';
  if (h === 'linkedin.com' || h.endsWith('.linkedin.com')) return 'linkedin';
  return null;
}

/**
 * The reply or comment box that is open. On X, the home composer is ignored: a box counts when it is in a
 * reply dialog or a post, or anywhere on a post's own page (/user/status/id), where X puts the reply box
 * below the post rather than inside it.
 */
export function findReplyBox(doc: Document, platform: ReplyPlatform): HTMLElement | null {
  const onPostPage = /\/status\/\d+/.test(doc.location?.pathname ?? '');
  for (const selector of COMPOSER_SELECTORS[platform]) {
    const candidates = Array.from(doc.querySelectorAll<HTMLElement>(selector));
    const box = candidates.find(
      (el) =>
        platform === 'linkedin' ||
        onPostPage ||
        /reply/i.test(el.getAttribute('placeholder') ?? '') ||
        el.closest('[role="dialog"], article') !== null,
    );
    if (box) return box;
  }
  return null;
}

/**
 * Why the drafter should not draft here, or null to go ahead. The owner can still press "Draft anyway".
 * - Your own post: replying to yourself (often your own earlier reply) reads as a duplicate.
 * - You already replied and the author has not answered since.
 */
export function draftBlockReason(input: {
  postAuthor: string;
  ownHandle: string;
  alreadyReplied: boolean;
  mineOnPage: boolean;
  authorAnsweredAfterMine: boolean;
}): string | null {
  const author = input.postAuthor.replace(/^@/, '').trim().toLowerCase();
  const own = input.ownHandle.replace(/^@/, '').trim().toLowerCase();
  if (own && author === own) {
    return 'This is your own post. XRep does not draft replies to yourself.';
  }
  if ((input.alreadyReplied || input.mineOnPage) && !input.authorAnsweredAfterMine) {
    const who = author ? `@${author}` : 'the author';
    return `You already replied here. Waiting for ${who} to respond before drafting another.`;
  }
  return null;
}

/**
 * True while XRep's automation is posting from this tab. The drafter then stays out of the way:
 * its auto-draft used to write its own reply over the automation's text in the same box.
 */
let automationBusy = false;
export function setAutomationBusy(busy: boolean): void {
  automationBusy = busy;
}

/**
 * Messages the background. Gives undefined instead of throwing when XRep was reloaded under this tab:
 * sendMessage then throws at once rather than rejecting, which `.catch()` would miss.
 */
async function ask<T>(message: unknown): Promise<T | undefined> {
  try {
    return (await chrome.runtime.sendMessage(message)) as T;
  } catch {
    return undefined;
  }
}

const RELOAD_TAB_MESSAGE = 'XRep was updated. Reload this tab (⌘R) to use it.';

/** Busy locally, or the background says automation is driving this tab (it opens the page first). */
async function automationOwnsTab(): Promise<boolean> {
  if (automationBusy) return true;
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'IS_AUTOMATION_TAB' })) as { busy?: boolean } | undefined;
    return Boolean(res?.busy);
  } catch {
    return false;
  }
}

/** A short line in the popup's post header: the "·" separator or a time such as "1h", "16h" or "Dec 12". */
const HEADER_TOKEN = /^(·|\d+[smhd]|[A-Z][a-z]{2} \d{1,2}(, \d{4})?)$/;

/**
 * The post in X's reply popup. The popup shows the post, then "Replying to @handle", then the
 * reply box. Prefer the post's own [lang] text block; otherwise take the popup's text above the
 * "Replying to" line, after the author's @handle and the time.
 */
export function dialogPostContext(dialog: Element, doc: Document): PostContext {
  const fullText = (dialog as HTMLElement).innerText ?? dialog.textContent ?? '';
  const handle = fullText.match(/Replying to\s+@(\w{1,15})/)?.[1] ?? '';
  const href =
    Array.from(dialog.querySelectorAll('a[href*="/status/"]'))
      .map((a) => a.getAttribute('href') ?? '')
      .find((h) => /\/status\/\d+$/.test(h)) ?? '';
  const postUrl = href ? new URL(href, doc.location?.origin ?? 'https://x.com').toString() : '';
  const linkHandle = href.match(/^\/([^/]+)\/status\//)?.[1] ?? '';
  const authorName =
    dialog.querySelector('[data-testid="User-Name"]')?.textContent?.trim() ||
    (handle || linkHandle ? `@${handle || linkHandle}` : '');

  const textEl = postTextElement(dialog);
  if (textEl) {
    return { postText: (textEl.innerText ?? textEl.textContent ?? '').trim(), authorName, postUrl };
  }

  const lines = fullText.split('\n').map((l) => l.trim()).filter(Boolean);
  const replyingAt = lines.findIndex((l) => l.startsWith('Replying to'));
  const above = replyingAt >= 0 ? lines.slice(0, replyingAt) : [];
  const handleAt = handle ? above.findIndex((l) => l.includes(`@${handle}`)) : -1;
  let body = handleAt >= 0 ? above.slice(handleAt + 1) : above.filter((l) => l !== 'Drafts');
  // The handle line may carry the time ("@x · 1h"), or the time may follow on its own lines.
  while (body.length > 0 && HEADER_TOKEN.test(body[0])) body = body.slice(1);
  return { postText: body.join('\n').trim(), authorName, postUrl };
}

/** The post the box replies to: its text, its author and a link to it. */
export function postContextFor(box: HTMLElement, platform: ReplyPlatform): PostContext {
  const doc = box.ownerDocument;
  if (platform === 'x') {
    // In the reply popup, read only the popup: climbing out of it lands on the timeline behind,
    // and the draft would answer some other post.
    const dialog = box.closest('[role="dialog"]');
    if (dialog) return dialogPostContext(dialog, doc);
    // Elsewhere, go up from the reply box to the nearest block that holds the post's text. This
    // covers the old layout (tweet article) and the new one (plain article with a [lang] block).
    let root: Element | null = null;
    let textEl: HTMLElement | null = null;
    for (let node: Element | null = box.parentElement; node && node !== doc.body; node = node.parentElement) {
      textEl = postTextElement(node);
      if (textEl) {
        root = node;
        break;
      }
    }
    if (!textEl) {
      const fallback = doc.querySelector(POST_ARTICLE_SELECTOR);
      textEl = fallback ? postTextElement(fallback) : null;
      root = fallback;
    }
    const href =
      Array.from(root?.querySelectorAll('a[href*="/status/"]') ?? [])
        .map((a) => a.getAttribute('href') ?? '')
        .find((h) => /\/status\/\d+$/.test(h)) ?? '';
    const handle = href.match(/^\/([^/]+)\/status\//)?.[1] ?? '';
    return {
      postText: textEl?.innerText?.trim() || textEl?.textContent?.trim() || '',
      authorName:
        root?.querySelector('[data-testid="User-Name"]')?.textContent?.trim() ?? (handle ? `@${handle}` : ''),
      postUrl: href ? new URL(href, doc.location?.origin ?? 'https://x.com').toString() : doc.location?.href ?? '',
    };
  }
  const container = box.closest('.feed-shared-update-v2, article, .occludable-update') ?? box.closest('[role="dialog"]');
  return {
    postText: container?.querySelector('.update-components-text, .feed-shared-text')?.textContent?.trim() ?? '',
    authorName: container?.querySelector('.update-components-actor__name')?.textContent?.trim() ?? '',
    postUrl: doc.location?.href ?? '',
  };
}

/**
 * Types the draft into the box, replacing what is there. Returns true only when the box now
 * holds exactly the draft. Uses execCommand first, which rich editors such as Draft.js accept.
 */
/** The text in a reply box, whether X's plain textarea or an editable div. */
export function boxText(box: HTMLElement): string {
  return composerText(box);
}

export function typeIntoBox(box: HTMLElement, text: string): boolean {
  if (box instanceof HTMLTextAreaElement) {
    // X's composer is a React-controlled textarea; see setTextareaValue.
    setTextareaValue(box, text);
    return box.value.trim() === text.trim();
  }
  const doc = box.ownerDocument;
  box.focus();
  const range = doc.createRange();
  range.selectNodeContents(box);
  const selection = doc.getSelection();
  selection?.removeAllRanges();
  selection?.addRange(range);

  let inserted = false;
  try {
    inserted = doc.execCommand?.('insertText', false, text) ?? false;
  } catch {
    inserted = false;
  }
  if (!inserted || (box.textContent ?? '').trim() !== text.trim()) {
    box.textContent = text;
    box.dispatchEvent(new InputEvent('input', { bubbles: true, inputType: 'insertText', data: text }));
  }
  return (box.textContent ?? '').trim() === text.trim();
}

// ---- preferences (per viewer, in chrome.storage.local) ---------------------------------------

export interface Prefs {
  autoDraftOnOpen: boolean;
  profileByPost: Record<string, string>;
}

/**
 * Drafting is manual unless the viewer ticks "Auto-draft". The switch is stored as `autoDraftV2`: the
 * old `autoDraftOnOpen` defaulted to on, and the owner asked for manual (Dec 16 2026), so it is ignored.
 */
interface StoredPrefs {
  autoDraftV2?: boolean;
  profileByPost?: Record<string, string>;
}

export function prefsFromStorage(stored: StoredPrefs | undefined): Prefs {
  return { autoDraftOnOpen: stored?.autoDraftV2 === true, profileByPost: stored?.profileByPost ?? {} };
}

async function loadPrefs(): Promise<Prefs> {
  try {
    const res = await chrome.storage.local.get(PREF_KEY);
    return prefsFromStorage(res[PREF_KEY] as StoredPrefs | undefined);
  } catch {
    return prefsFromStorage(undefined);
  }
}

async function savePrefs(prefs: Prefs): Promise<void> {
  const keys = Object.keys(prefs.profileByPost);
  const trimmed: Record<string, string> = {};
  for (const key of keys.slice(-MAX_REMEMBERED_POSTS)) trimmed[key] = prefs.profileByPost[key];
  try {
    const stored: StoredPrefs = { autoDraftV2: prefs.autoDraftOnOpen, profileByPost: trimmed };
    await chrome.storage.local.set({ [PREF_KEY]: stored });
  } catch {
    // Preferences are a convenience; the drafter works without them.
  }
}

// ---- mark and overlay --------------------------------------------------------------------------

const STYLE = `
  :host { all: initial; }
  .mark { position: absolute; top: 0; left: 0; width: 26px; height: 26px; border: 0; border-radius: 7px;
    background: linear-gradient(#3b82f6, #1d4ed8); color: #fff; font: 700 13px/26px -apple-system, system-ui, sans-serif;
    box-shadow: 0 2px 6px rgba(0,0,0,.25); cursor: pointer; padding: 0; }
  .panel { position: absolute; top: 32px; right: 0; width: 280px; background: #fff; color: #14161a; border: 1px solid #2563eb;
    border-radius: 12px; padding: 12px; box-shadow: 0 6px 18px rgba(0,0,0,.15); font: 13px/1.4 -apple-system, system-ui, sans-serif; }
  .panel[hidden] { display: none; }
  .title { font-weight: 600; margin-bottom: 8px; }
  .row { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 8px; }
  button.btn { font: inherit; font-size: 12px; padding: 6px 10px; border-radius: 8px; border: 1px solid #16a34a; background: #fff; color: #16a34a; cursor: pointer; }
  button.btn.on { background: #eef3ff; border-color: #2563eb; color: #14161a; font-weight: 600; }
  button.btn:disabled { opacity: .45; cursor: default; }
  .status { margin-top: 8px; font-size: 12px; color: #6b7280; }
  label.toggle { display: flex; align-items: center; gap: 8px; margin-top: 10px; font-size: 12px; }
  @media (prefers-color-scheme: dark) {
    .panel { background: #181b21; color: #e8eaee; border-color: #60a5fa; }
    .status { color: #9aa3b2; }
    button.btn { background: #181b21; }
    button.btn.on { background: #1b2333; color: #e8eaee; }
  }
`;

function el<K extends keyof HTMLElementTagNameMap>(
  doc: Document,
  tag: K,
  props: Partial<HTMLElementTagNameMap[K]> & { className?: string } = {},
  text?: string,
): HTMLElementTagNameMap[K] {
  const node = doc.createElement(tag);
  const { className, ...rest } = props;
  Object.assign(node, rest);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

async function requestBudget(): Promise<BudgetAccount[]> {
  try {
    const res = (await chrome.runtime.sendMessage({ type: 'REPLY_BUDGET' })) as { accounts?: BudgetAccount[] };
    return res?.accounts ?? [];
  } catch {
    return [];
  }
}

function mountMark(box: HTMLElement, platform: ReplyPlatform): void {
  const doc = box.ownerDocument;
  const host = el(doc, 'div');
  host.setAttribute('data-xrep-drafter', platform);
  host.style.cssText = 'position: fixed; z-index: 2147483646; width: 26px; height: 26px; margin: 0; padding: 0;';
  const root = host.attachShadow({ mode: 'open' });
  root.appendChild(el(doc, 'style', {}, STYLE));

  const mark = el(doc, 'button', { className: 'mark', type: 'button' }, 'X');
  mark.setAttribute('aria-label', 'XRep draft reply');
  const panel = el(doc, 'div', { className: 'panel' });
  panel.hidden = true;
  const title = el(doc, 'div', { className: 'title' }, platform === 'linkedin' ? 'XRep · Comment as' : 'XRep · Draft reply');
  const chooser = el(doc, 'div', { className: 'row' });
  const actions = el(doc, 'div', { className: 'row' });
  const draftBtn = el(doc, 'button', { className: 'btn', type: 'button' }, 'Draft now');
  const status = el(doc, 'div', { className: 'status' });
  const toggleLabel = el(doc, 'label', { className: 'toggle' });
  const toggle = el(doc, 'input', { type: 'checkbox' });
  toggleLabel.append(toggle, ' Auto-draft when I open a reply');
  actions.append(draftBtn);
  panel.append(title, chooser, actions, status, toggleLabel);
  root.append(mark, panel);
  doc.body.appendChild(host);

  let accounts: BudgetAccount[] = [];
  let chosenId: string | null = null;
  let prefs: Prefs = prefsFromStorage(undefined);
  let ctx = postContextFor(box, platform);

  const selectedAccount = (): BudgetAccount | undefined =>
    accountsForPlatform(accounts, platform).find((a) => a.id === chosenId) ??
    (platform === 'x' ? accountsForPlatform(accounts, platform)[0] : undefined);

  const renderChooser = (): void => {
    chooser.replaceChildren();
    if (platform !== 'linkedin') return;
    for (const account of accountsForPlatform(accounts, platform)) {
      const chip = el(doc, 'button', { className: account.id === chosenId ? 'btn on' : 'btn', type: 'button' }, account.label);
      chip.setAttribute('role', 'radio');
      chip.setAttribute('aria-checked', String(account.id === chosenId));
      chip.addEventListener('click', () => {
        chosenId = account.id;
        prefs.profileByPost[ctx.postUrl] = account.id;
        void savePrefs(prefs);
        renderChooser();
        setStatus('');
        if (decideOnClick({ platform, profileChosen: true }) === 'draft') void runDraft();
      });
      chooser.appendChild(chip);
    }
  };

  const setStatus = (text: string): void => {
    status.textContent = text;
  };

  /** Set after the drafter refused because the owner already replied; the next click drafts anyway. */
  let draftAnywayArmed = false;
  const runDraft = async (): Promise<void> => {
    if (await automationOwnsTab()) {
      setStatus('XRep automation is posting from this tab; the drafter is paused.');
      return;
    }
    const account = selectedAccount();
    if (!account) {
      // After XRep is reloaded, scripts in already-open tabs lose their link to the extension
      // (chrome.runtime.id goes away), so the account list comes back empty.
      if (!chrome.runtime?.id) {
        setStatus(RELOAD_TAB_MESSAGE);
        return;
      }
      domLog('WARN', `${platform}: no account selected for the draft`);
      accounts = await requestBudget();
      if (selectedAccount()) {
        void runDraft();
        return;
      }
      setStatus('No XRep account for this site, or the XRep Mac app is not running. Check the Mac app.');
      return;
    }
    // Re-read the post now, and give a popup that is still rendering a moment to show its text.
    ctx = postContextFor(box, platform);
    for (let i = 0; i < POST_TEXT_WAIT_POLLS && !ctx.postText.trim(); i++) {
      await new Promise((resolve) => setTimeout(resolve, 300));
      ctx = postContextFor(box, platform);
    }
    if (!ctx.postText.trim()) {
      // Never ask Claude without the post: it answers "I don't see a post" and that would be typed in.
      domLog('WARN', `${platform}: could not read the post text on ${location.pathname}; draft skipped`);
      setStatus("Couldn't read this post's text, so nothing was drafted.");
      return;
    }
    // One reply per post until the author answers. "Draft anyway" (a second click) overrides.
    if (platform === 'x' && !draftAnywayArmed) {
      const postId = ctx.postUrl.match(/\/status\/(\d+)/)?.[1] ?? '';
      const postAuthor = ctx.postUrl.match(/x\.com\/([^/]+)\/status\//)?.[1] ?? ctx.authorName;
      const status = await ask<{ alreadyReplied?: boolean; ownHandle?: string }>({
        type: 'REPLY_STATUS',
        postUrl: ctx.postUrl,
      });
      const page = replyThreadState(doc, postId, postAuthor, status?.ownHandle ?? '');
      const blocked = draftBlockReason({
        postAuthor,
        ownHandle: status?.ownHandle ?? '',
        alreadyReplied: Boolean(status?.alreadyReplied),
        mineOnPage: page.mineOnPage,
        authorAnsweredAfterMine: page.authorAnsweredAfterMine,
      });
      if (blocked) {
        domLog('INFO', `x: not drafting for ${ctx.postUrl || 'this post'}: ${blocked}`);
        setStatus(blocked);
        panel.hidden = false;
        draftAnywayArmed = true;
        draftBtn.textContent = 'Draft anyway';
        return;
      }
    }
    draftAnywayArmed = false;
    draftBtn.textContent = 'Draft now';
    draftBtn.disabled = true;
    setStatus('Drafting…');
    const existingText = boxText(box).trim();
    try {
      const res = await ask<ReplyDraftResult>({
        type: 'REPLY_DRAFT',
        platform,
        accountId: account.id,
        postUrl: ctx.postUrl,
        postText: ctx.postText,
        authorName: ctx.authorName,
        existingText,
        profileLabel: account.label,
        profileKind: account.kind,
      });
      if (!res) {
        setStatus(RELOAD_TAB_MESSAGE);
        return;
      }
      if (!res.ok) {
        setStatus(res.message);
        return;
      }
      // Automation may have started while Claude was drafting; never type over its reply.
      if (await automationOwnsTab()) {
        setStatus('XRep automation is posting from this tab; the draft was not typed.');
        return;
      }
      setStatus('Typing…');
      // Type it like a person; if the box ends up with anything else, replace it in one go.
      const typed =
        (await typeLikeAPerson(box, res.text, DRAFTER_TYPING_SPEED, platform === 'x' ? 'paste' : 'insertText')) ||
        typeIntoBox(box, res.text);
      if (!typed) {
        domLog('WARN', `${platform}: typing into the reply box failed (editor did not accept the text)`);
        setStatus('Could not type into the box. Nothing was sent.');
        return;
      }
      // A draft is not a reply: it counts against the daily cap only when the owner clicks Reply.
      pendingCount = { accountId: account.id, postUrl: ctx.postUrl };
      setStatus('Typed. Read it, edit if you like, then click Reply.');
      // Get out of the way so the draft can be read; the mark stays to draft again.
      setTimeout(() => { panel.hidden = true; }, PANEL_AUTOCLOSE_MS);
    } finally {
      draftBtn.disabled = false;
    }
  };

  // Count the reply once, when the owner sends a box this drafter typed into. Capture phase, so the
  // click is seen before X clears the box; the draft text must still be there.
  let pendingCount: { accountId: string; postUrl: string } | null = null;
  const onSendClick = (event: Event): void => {
    if (!pendingCount || !box.isConnected) return;
    const sendButton = platform === 'x' ? findComposerButton(box) : null;
    if (!sendButton || !(event.target instanceof Node) || !sendButton.contains(event.target)) return;
    const text = boxText(box).trim();
    if (!text) return;
    const { accountId, postUrl } = pendingCount;
    pendingCount = null;
    void ask({ type: 'REPLY_TYPED', platform, accountId, postUrl, charCount: text.length });
  };
  doc.addEventListener('click', onSendClick, true);

  const position = (): void => {
    if (!box.isConnected) {
      host.style.display = 'none';
      return;
    }
    const rect = box.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) {
      host.style.display = 'none';
      return;
    }
    host.style.display = '';
    // Sit in the composer's toolbar row, just left of its Reply button, so the mark and its panel
    // never cover the text being written. Without a Reply button, fall back to the box's corner.
    const sendRect = platform === 'x' ? findComposerButton(box)?.getBoundingClientRect() : undefined;
    if (sendRect && sendRect.width > 0) {
      host.style.top = `${Math.max(0, sendRect.top + (sendRect.height - MARK_SIZE) / 2)}px`;
      host.style.left = `${Math.max(0, sendRect.left - MARK_SIZE - 10)}px`;
      return;
    }
    host.style.top = `${Math.max(0, rect.top - 10)}px`;
    host.style.left = `${Math.max(0, rect.right - 16)}px`;
  };
  let frame = 0;
  const schedulePosition = (): void => {
    if (frame) return;
    frame = requestAnimationFrame(() => {
      frame = 0;
      position();
    });
  };
  doc.defaultView?.addEventListener('scroll', schedulePosition, { passive: true, capture: true });
  doc.defaultView?.addEventListener('resize', schedulePosition);
  // Place the mark now, not after the account list loads: that call can be slow or never answer.
  // X animates its reply dialog open and moves the box as you type, so keep tracking it, and
  // remove the mark once the box is gone (a new box gets a new mark).
  position();
  const tracker = setInterval(() => {
    if (!box.isConnected) {
      clearInterval(tracker);
      doc.removeEventListener('click', onSendClick, true);
      host.remove();
      return;
    }
    position();
  }, MARK_TRACK_MS);

  mark.addEventListener('click', () => {
    panel.hidden = !panel.hidden;
    if (panel.hidden) return;
    const action = decideOnClick({ platform, profileChosen: Boolean(chosenId) });
    if (action === 'ask_profile') {
      setStatus('Choose a profile, then Draft.');
      renderChooser();
    } else {
      void runDraft();
    }
  });
  draftBtn.addEventListener('click', () => {
    if (decideOnClick({ platform, profileChosen: Boolean(chosenId) }) === 'ask_profile') {
      setStatus('Choose a profile first.');
      return;
    }
    void runDraft();
  });
  toggle.addEventListener('change', () => {
    prefs.autoDraftOnOpen = toggle.checked;
    void savePrefs(prefs);
  });

  // Load the account list and the viewer's prefs, then decide what to do on open.
  void (async () => {
    prefs = await loadPrefs();
    toggle.checked = prefs.autoDraftOnOpen;
    accounts = await requestBudget();
    chosenId = prefs.profileByPost[ctx.postUrl] ?? null;
    if (platform === 'x') chosenId = selectedAccount()?.id ?? null;
    renderChooser();
    position();

    const action = decideOnOpen({
      autoDraftOnOpen: prefs.autoDraftOnOpen,
      platform,
      profileChosen: Boolean(chosenId),
    });
    if (action === 'ask_profile') {
      panel.hidden = false;
      setStatus('Choose a profile, then Draft.');
    } else if (action === 'draft') {
      panel.hidden = false;
      void runDraft();
    }
  })();
}

/** Watches the page for reply and comment boxes and mounts the XRep mark on each one once. */
/** Sends one DOM log line to the Mac app's log file, through the background worker. Never throws. */
function domLog(level: 'ERROR' | 'WARN' | 'INFO' | 'DEBUG', message: string): void {
  try {
    void chrome.runtime.sendMessage({ type: 'DEBUG_LOG', level, source: 'dom', message }).catch(() => undefined);
  } catch {
    // The extension context is gone (reloaded). Logging is best effort.
  }
}

export function startReplyDrafter(platform: ReplyPlatform): void {
  const seen = new WeakSet<HTMLElement>();
  domLog('INFO', `${platform} drafter started on ${location.host}`);
  let scanQueued = false;
  const scan = (): void => {
    scanQueued = false;
    const box = findReplyBox(document, platform);
    if (box && !seen.has(box)) {
      seen.add(box);
      domLog('INFO', `${platform} reply box found on ${location.pathname}`);
      mountMark(box, platform);
    }
  };
  const observer = new MutationObserver(() => {
    if (scanQueued) return;
    scanQueued = true;
    setTimeout(scan, 250);
  });
  observer.observe(document.body, { childList: true, subtree: true });
  scan();
}
