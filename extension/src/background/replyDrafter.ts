// Background side of the reply drafter: asks the Mac app for the account budget, drafts with
// Claude, and records each typed reply with the Mac app. Nothing here touches a web page.

import { getConfig } from '../shared/storage';
import { bridgeUrlFor } from '../shared/bridge';

export { bridgeUrlFor };
import {
  buildReplyPrompt,
  checkBudgetAllows,
  cleanDraft,
  type BridgeBudget,
  type ReplyPlatform,
} from '../shared/replyDrafter';
import { callAnthropicText } from './claudeClient';
import { sendDebugLog } from './debugLog';

export interface ReplyDraftRequest {
  platform: ReplyPlatform;
  accountId: string;
  postUrl: string;
  postText: string;
  authorName: string;
  existingText: string;
  profileLabel: string;
  profileKind: 'personal' | 'company_page';
}

export type ReplyDraftResult = { ok: true; text: string } | { ok: false; message: string };

/** GET /accounts/reply-budget on the Mac app. Returns null when the app is not reachable. */
export async function fetchReplyBudget(bridgeUrl: string, fetchFn: typeof fetch = fetch): Promise<BridgeBudget | null> {
  try {
    const res = await fetchFn(`${bridgeUrl.replace(/\/$/, '')}/accounts/reply-budget`);
    if (!res.ok) return null;
    return (await res.json()) as BridgeBudget;
  } catch {
    return null;
  }
}

/** POST /drafts/typed: counts one typed reply against the account's daily cap. */
export async function recordTypedReply(
  bridgeUrl: string,
  accountId: string,
  platform: ReplyPlatform,
  postUrl: string,
  charCount: number,
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; reason?: string }> {
  try {
    const res = await fetchFn(`${bridgeUrl.replace(/\/$/, '')}/drafts/typed`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ accountId, platform, postUrl, charCount, typedAt: new Date().toISOString() }),
    });
    const body = (await res.json().catch(() => ({}))) as { ok?: boolean; reason?: string };
    return res.ok ? { ok: true } : { ok: false, reason: body.reason ?? `status ${res.status}` };
  } catch {
    return { ok: false, reason: 'XRep Mac app is not reachable.' };
  }
}

/**
 * Drafts one reply. The budget is checked before Claude is called, so a paused or capped
 * account costs nothing and types nothing.
 */
export async function draftReplyForPage(req: ReplyDraftRequest, fetchFn: typeof fetch = fetch): Promise<ReplyDraftResult> {
  const config = await getConfig();
  if (!config.anthropicKeySaved) {
    void sendDebugLog('WARN', 'drafter', `${req.platform}: draft refused, no Anthropic key saved`);
    return { ok: false, message: 'Add your Anthropic API key in XRep Settings first.' };
  }

  const budget = await fetchReplyBudget(bridgeUrlFor(config), fetchFn);
  const check = checkBudgetAllows(budget, req.accountId);
  if (!check.ok) {
    void sendDebugLog('INFO', 'drafter', `${req.platform}: draft refused by budget: ${check.reason}`);
    return { ok: false, message: check.reason };
  }

  const prompt = buildReplyPrompt({
    platform: req.platform,
    postText: req.postText,
    authorName: req.authorName,
    existingText: req.existingText,
    profileLabel: req.profileLabel,
    kind: req.profileKind,
    personaPrompt: config.personaPrompt,
    userBio: config.userBio,
  });

  try {
    const raw = await callAnthropicText(config, prompt.system, prompt.user, 400, fetchFn);
    const text = cleanDraft(raw, req.platform);
    if (!text) {
      void sendDebugLog('WARN', 'drafter', `${req.platform}: Claude returned an empty draft`);
      return { ok: false, message: 'The draft came back empty. Try again.' };
    }
    // Logs the length only, never the draft or the post text.
    void sendDebugLog('INFO', 'drafter', `${req.platform}: draft ready (${text.length} chars)`);
    return { ok: true, text };
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    void sendDebugLog('ERROR', 'drafter', `${req.platform}: draft failed: ${message}`);
    return { ok: false, message };
  }
}
