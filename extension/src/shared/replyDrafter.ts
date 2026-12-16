// Pure reply-drafter logic: what to do when a reply box opens, what to ask Claude,
// how to clean the answer, and whether the Mac app's caps allow typing.
// No DOM and no network here, so it is unit-tested directly.

import { NATURAL_STYLE_RULE } from './replyStyle';

export type ReplyPlatform = 'x' | 'linkedin';

export interface BudgetAccount {
  id: string;
  platform: ReplyPlatform;
  kind: 'personal' | 'company_page';
  label: string;
  repliesSentToday: number;
  dailyReplyCap: number;
}

export interface BridgeBudget {
  ok: boolean;
  paused: boolean;
  pauseMessage: string;
  accounts: BudgetAccount[];
}

/** Hard limits per platform. X caps a reply at 280 characters; LinkedIn comments at 1250. */
export const MAX_REPLY_CHARS: Record<ReplyPlatform, number> = { x: 280, linkedin: 1250 };

export type OpenAction = 'draft' | 'ask_profile' | 'wait';

/** What happens when a reply box opens. LinkedIn always asks for a profile first. */
export function decideOnOpen(input: { autoDraftOnOpen: boolean; platform: ReplyPlatform; profileChosen: boolean }): OpenAction {
  if (input.platform === 'linkedin' && !input.profileChosen) return 'ask_profile';
  return input.autoDraftOnOpen ? 'draft' : 'wait';
}

/** What happens when the owner clicks the XRep mark or Draft. */
export function decideOnClick(input: { platform: ReplyPlatform; profileChosen: boolean }): 'draft' | 'ask_profile' {
  if (input.platform === 'linkedin' && !input.profileChosen) return 'ask_profile';
  return 'draft';
}

/** The accounts a reply can be made from. X has one profile; LinkedIn has personal and company pages. */
export function accountsForPlatform(accounts: BudgetAccount[], platform: ReplyPlatform): BudgetAccount[] {
  return accounts.filter((a) => a.platform === platform);
}

export interface PromptInput {
  platform: ReplyPlatform;
  postText: string;
  authorName: string;
  existingText: string;
  profileLabel: string;
  kind: 'personal' | 'company_page';
  personaPrompt?: string;
  userBio?: string;
}

/** Builds the system and user prompts. The existing box text is context, never a new instruction. */
export function buildReplyPrompt(input: PromptInput): { system: string; user: string } {
  const max = MAX_REPLY_CHARS[input.platform];
  const voice =
    input.kind === 'company_page'
      ? 'You reply as a company page, so use "we" and keep it about the work, not the people.'
      : 'You reply as the owner, in first person.';
  const system = [
    `You write one reply to a post on ${input.platform === 'x' ? 'X' : 'LinkedIn'}.`,
    voice,
    `Keep it under ${max} characters.`,
    'Output only the reply text: no quotes, no labels, no preamble.',
    'Do not invent facts about the author, the product or the owner.',
    'When asked to rewrite a draft, keep its point and meaning, the same tone, and who it answers. Change only wording or format.',
    input.existingText.trim() ? '' : NATURAL_STYLE_RULE,
    input.personaPrompt ? `Voice guidance: ${input.personaPrompt}` : '',
    input.userBio ? `About the owner: ${input.userBio}` : '',
  ]
    .filter(Boolean)
    .join('\n');

  const postBlock = `Post by ${input.authorName || 'unknown author'}:\n"""\n${input.postText}\n"""`;
  const user = input.existingText.trim()
    ? `Rewrite this reply the owner started. Keep its point, tone, and who it answers. Change only wording or format.\n\n${postBlock}\n\nOwner's draft:\n"""\n${input.existingText.trim()}\n"""`
    : `Write a reply to this post.\n\n${postBlock}`;
  return { system, user };
}

/** Trims the model's answer to plain text and keeps it under the platform limit. */
export function cleanDraft(raw: string, platform: ReplyPlatform): string {
  let text = raw.trim();
  if (/^["“'].*["”']$/s.test(text)) text = text.slice(1, -1).trim();
  const max = MAX_REPLY_CHARS[platform];
  if (text.length <= max) return text;
  const cut = text.slice(0, max);
  const lastSpace = cut.lastIndexOf(' ');
  return (lastSpace > 0 ? cut.slice(0, lastSpace) : cut).trim();
}

export type BudgetCheck = { ok: true } | { ok: false; reason: string };

/** Fails closed: nothing is typed unless the Mac app is reachable, not paused, and under the cap. */
export function checkBudgetAllows(budget: BridgeBudget | null, accountId: string): BudgetCheck {
  if (!budget || !budget.ok) {
    return { ok: false, reason: 'XRep Mac app is not reachable. Nothing was typed.' };
  }
  if (budget.paused) {
    return { ok: false, reason: budget.pauseMessage || 'Paused after a platform warning. Nothing was typed.' };
  }
  const account = budget.accounts.find((a) => a.id === accountId);
  if (!account) {
    return { ok: false, reason: 'That account is not set up in the XRep Mac app.' };
  }
  if (account.repliesSentToday >= account.dailyReplyCap) {
    return { ok: false, reason: `Daily reply cap reached (${account.dailyReplyCap}). Nothing was typed.` };
  }
  return { ok: true };
}
