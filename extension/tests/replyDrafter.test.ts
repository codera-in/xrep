import { beforeEach, describe, expect, it } from 'vitest';
import {
  accountsForPlatform,
  buildReplyPrompt,
  checkBudgetAllows,
  cleanDraft,
  decideOnClick,
  decideOnOpen,
  MAX_REPLY_CHARS,
  type BridgeBudget,
  type BudgetAccount,
} from '../src/shared/replyDrafter';
import { draftReplyForPage, fetchReplyBudget, recordTypedReply } from '../src/background/replyDrafter';
import { DEFAULT_CONFIG, saveConfig } from '../src/shared/storage';

const X_ME: BudgetAccount = { id: 'x1', platform: 'x', kind: 'personal', label: 'X · Me', repliesSentToday: 0, dailyReplyCap: 10 };
const LI_ME: BudgetAccount = { id: 'li1', platform: 'linkedin', kind: 'personal', label: 'LinkedIn · Me', repliesSentToday: 0, dailyReplyCap: 10 };
const LI_PAGE: BudgetAccount = { id: 'li2', platform: 'linkedin', kind: 'company_page', label: 'LinkedIn · Acme', repliesSentToday: 0, dailyReplyCap: 3 };

function budget(overrides: Partial<BridgeBudget> = {}): BridgeBudget {
  return { ok: true, paused: false, pauseMessage: '', accounts: [X_ME, LI_ME, LI_PAGE], ...overrides };
}

function setupChrome() {
  const store: Record<string, unknown> = {};
  (globalThis as unknown as { chrome: unknown }).chrome = {
    storage: {
      local: {
        get: async (key: string | string[]) => {
          const keys = Array.isArray(key) ? key : [key];
          const out: Record<string, unknown> = {};
          for (const k of keys) if (k in store) out[k] = store[k];
          return out;
        },
        set: async (obj: Record<string, unknown>) => {
          Object.assign(store, obj);
        },
      },
    },
  };
  return store;
}

type FakeCall = { url: string; init?: RequestInit };
function fakeFetch(handler: (url: string, init?: RequestInit) => { status: number; body: unknown }) {
  const calls: FakeCall[] = [];
  const fn = (async (url: string, init?: RequestInit) => {
    calls.push({ url, init });
    const res = handler(url, init);
    return new Response(JSON.stringify(res.body), { status: res.status, headers: { 'content-type': 'application/json' } });
  }) as unknown as typeof fetch;
  return { fn, calls };
}

describe('decideOnOpen / decideOnClick', () => {
  it('X: auto-draft on drafts straight away, auto-draft off waits for a click', () => {
    expect(decideOnOpen({ autoDraftOnOpen: true, platform: 'x', profileChosen: false })).toBe('draft');
    expect(decideOnOpen({ autoDraftOnOpen: false, platform: 'x', profileChosen: false })).toBe('wait');
  });

  it('LinkedIn: always asks for the profile before drafting', () => {
    expect(decideOnOpen({ autoDraftOnOpen: true, platform: 'linkedin', profileChosen: false })).toBe('ask_profile');
    expect(decideOnOpen({ autoDraftOnOpen: false, platform: 'linkedin', profileChosen: false })).toBe('ask_profile');
  });

  it('LinkedIn: after a profile is chosen, auto-draft drafts', () => {
    expect(decideOnOpen({ autoDraftOnOpen: true, platform: 'linkedin', profileChosen: true })).toBe('draft');
    expect(decideOnOpen({ autoDraftOnOpen: false, platform: 'linkedin', profileChosen: true })).toBe('wait');
  });

  it('click: X drafts; LinkedIn asks for a profile until one is chosen', () => {
    expect(decideOnClick({ platform: 'x', profileChosen: false })).toBe('draft');
    expect(decideOnClick({ platform: 'linkedin', profileChosen: false })).toBe('ask_profile');
    expect(decideOnClick({ platform: 'linkedin', profileChosen: true })).toBe('draft');
  });
});

describe('accountsForPlatform', () => {
  it('X lists only X accounts; LinkedIn lists the personal profile and each company page', () => {
    const all = [X_ME, LI_ME, LI_PAGE];
    expect(accountsForPlatform(all, 'x').map((a) => a.id)).toEqual(['x1']);
    expect(accountsForPlatform(all, 'linkedin').map((a) => a.id)).toEqual(['li1', 'li2']);
  });
});

describe('buildReplyPrompt', () => {
  const base = {
    platform: 'x' as const,
    postText: 'Shipped our billing rewrite today.',
    authorName: 'Priya Nair',
    profileLabel: 'X · Me',
    kind: 'personal' as const,
  };

  it('asks for a fresh reply when the box is empty and states the character limit', () => {
    const p = buildReplyPrompt({ ...base, existingText: '' });
    expect(p.user).toContain('Write a reply');
    expect(p.user).toContain('Shipped our billing rewrite today.');
    expect(p.system).toContain(String(MAX_REPLY_CHARS.x));
  });

  it('uses the existing text as context and asks for a rewrite that keeps its point', () => {
    const p = buildReplyPrompt({ ...base, existingText: 'nice work, billing rewrites are rough' });
    expect(p.user).toContain('Rewrite');
    expect(p.user).toContain('nice work, billing rewrites are rough');
    expect(p.system).toMatch(/point|meaning/i);
  });

  it('speaks as the company for a company page', () => {
    const p = buildReplyPrompt({ ...base, platform: 'linkedin', kind: 'company_page', profileLabel: 'LinkedIn · Acme', existingText: '' });
    expect(p.system).toMatch(/company page/i);
    expect(p.system).toContain(String(MAX_REPLY_CHARS.linkedin));
  });
});

describe('cleanDraft', () => {
  it('strips wrapping quotes and whitespace', () => {
    expect(cleanDraft('  "Congrats on shipping."  ', 'x')).toBe('Congrats on shipping.');
  });

  it('cuts an overlong X reply at a word boundary within 280 characters', () => {
    const long = 'word '.repeat(100).trim();
    const out = cleanDraft(long, 'x');
    expect(out.length).toBeLessThanOrEqual(280);
    expect(out.endsWith('word')).toBe(true);
  });

  it('returns an empty string when the model gave nothing', () => {
    expect(cleanDraft('   ', 'linkedin')).toBe('');
  });
});

describe('checkBudgetAllows', () => {
  it('fails closed when the Mac app cannot be reached', () => {
    const res = checkBudgetAllows(null, 'x1');
    expect(res.ok).toBe(false);
  });

  it('refuses during a cooldown and says why', () => {
    const res = checkBudgetAllows(budget({ paused: true, pauseMessage: 'Paused until Fri after a platform warning.' }), 'x1');
    expect(res).toEqual({ ok: false, reason: 'Paused until Fri after a platform warning.' });
  });

  it('refuses an unknown account', () => {
    expect(checkBudgetAllows(budget(), 'missing').ok).toBe(false);
  });

  it('refuses once the daily reply cap is reached', () => {
    const capped = budget({ accounts: [{ ...LI_PAGE, repliesSentToday: 3 }] });
    const res = checkBudgetAllows(capped, 'li2');
    expect(res.ok).toBe(false);
    if (!res.ok) expect(res.reason).toContain('cap');
  });

  it('allows an account under its cap', () => {
    expect(checkBudgetAllows(budget(), 'x1')).toEqual({ ok: true });
  });
});

describe('background: bridge and Claude calls', () => {
  beforeEach(() => {
    setupChrome();
  });

  it('fetchReplyBudget reads GET /accounts/reply-budget and returns null when unreachable', async () => {
    const ok = fakeFetch(() => ({ status: 200, body: { ok: true, paused: false, pauseMessage: '', accounts: [X_ME] } }));
    const res = await fetchReplyBudget('http://127.0.0.1:4789', ok.fn);
    expect(res?.accounts[0].id).toBe('x1');
    expect(ok.calls[0].url).toBe('http://127.0.0.1:4789/accounts/reply-budget');

    const down = (async () => {
      throw new TypeError('Failed to fetch');
    }) as unknown as typeof fetch;
    expect(await fetchReplyBudget('http://127.0.0.1:4789', down)).toBeNull();
  });

  it('draftReplyForPage refuses without an Anthropic key and makes no calls', async () => {
    setupChrome();
    await saveConfig({ ...DEFAULT_CONFIG, anthropicKeySaved: false });
    const { fn, calls } = fakeFetch(() => ({ status: 200, body: {} }));
    const res = await draftReplyForPage(
      { platform: 'x', accountId: 'x1', postUrl: 'https://x.com/a/status/1', postText: 'hi', authorName: 'A', existingText: '', profileLabel: 'X · Me', profileKind: 'personal' },
      fn,
    );
    expect(res.ok).toBe(false);
    expect(calls).toHaveLength(0);
  });

  it('draftReplyForPage checks the budget first and never calls Claude when paused', async () => {
    setupChrome();
    await saveConfig({ ...DEFAULT_CONFIG, anthropicKeySaved: true });
    const { fn, calls } = fakeFetch((url) => {
      if (url.includes('/accounts/reply-budget')) {
        return { status: 200, body: { ok: true, paused: true, pauseMessage: 'Paused.', accounts: [X_ME] } };
      }
      return { status: 200, body: { content: [{ type: 'text', text: 'should not happen' }] } };
    });
    const res = await draftReplyForPage(
      { platform: 'x', accountId: 'x1', postUrl: 'https://x.com/a/status/1', postText: 'hi', authorName: 'A', existingText: '', profileLabel: 'X · Me', profileKind: 'personal' },
      fn,
    );
    expect(res.ok).toBe(false);
    expect(calls.some((c) => c.url.includes('anthropic'))).toBe(false);
  });

  it('draftReplyForPage returns the cleaned draft when the budget allows it', async () => {
    setupChrome();
    await saveConfig({ ...DEFAULT_CONFIG, anthropicKeySaved: true });
    const { fn } = fakeFetch((url) => {
      if (url.includes('/accounts/reply-budget')) {
        return { status: 200, body: { ok: true, paused: false, pauseMessage: '', accounts: [X_ME] } };
      }
      return { status: 200, body: { content: [{ type: 'text', text: '"Congrats on shipping."' }] } };
    });
    const res = await draftReplyForPage(
      { platform: 'x', accountId: 'x1', postUrl: 'https://x.com/a/status/1', postText: 'Shipped.', authorName: 'Priya', existingText: '', profileLabel: 'X · Me', profileKind: 'personal' },
      fn,
    );
    expect(res).toEqual({ ok: true, text: 'Congrats on shipping.' });
  });

  it('recordTypedReply posts the account and returns the bridge refusal reason', async () => {
    const { fn, calls } = fakeFetch(() => ({ status: 409, body: { ok: false, reason: 'cap' } }));
    const res = await recordTypedReply('http://127.0.0.1:4789', 'li2', 'linkedin', 'https://www.linkedin.com/feed/', 42, fn);
    expect(calls[0].url).toBe('http://127.0.0.1:4789/drafts/typed');
    expect(JSON.parse(String(calls[0].init?.body))).toMatchObject({ accountId: 'li2', platform: 'linkedin', charCount: 42 });
    expect(res).toEqual({ ok: false, reason: 'cap' });
  });
});
