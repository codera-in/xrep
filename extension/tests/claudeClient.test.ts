import { describe, expect, it, vi } from 'vitest';
import {
  buildSystemPrompt,
  generateDailyPostVariation,
  generateHooks,
  generateMentionReply,
  generateProductPost,
  generateReply,
  testApiKey,
  finishedReplyText,
  looksLikeLeakedReasoning,
} from '../src/background/claudeClient';
import { DEFAULT_CONFIG } from '../src/shared/storage';

describe('claudeClient', () => {
  it('includes userBio and connection-request adaptation rules in system prompt', () => {
    const prompt = buildSystemPrompt({
      personaPrompt: 'Be concise and helpful.',
      userBio: 'Building XRep from Bangalore.',
      niches: ['#buildinpublic', 'AI startup'],
    });
    expect(prompt).toContain('Be concise and helpful.');
    expect(prompt).toContain('Building XRep from Bangalore.');
    expect(prompt).toContain('connection request');
    expect(prompt).toContain('SKIP');
  });

  it('limits replies to what the owner has done and skips topics outside it', () => {
    const prompt = buildSystemPrompt({ personaPrompt: 'p', userBio: 'Builds Mac apps.', niches: [] });
    expect(prompt).toContain('the ONLY experience a reply may draw on):\nBuilds Mac apps.');
    expect(prompt).toContain('Never claim or imply first-hand experience');
    // A reply once invented "easydp customers ping me on twitter and i fix things same day".
    expect(prompt).toContain('no customers, users, support stories, numbers');
    expect(prompt).toMatch(/outside the user's experience[^\n]*SKIP/);
    expect(prompt).not.toContain('use ONLY when relevant');

    expect(prompt).toMatch(/connection request[^\n]*Name the products listed in the user's experience/);

    const noBio = buildSystemPrompt({ personaPrompt: 'p', userBio: '', niches: [] });
    expect(noBio).toContain('claim no experience at all');
  });

  it('keeps mention replies to real experience too', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ content: [{ type: 'text', text: 'thanks!' }] }),
    });
    await generateMentionReply(
      { ...DEFAULT_CONFIG, anthropicKeySaved: true },
      { authorHandle: 'a', authorName: 'A', text: 'hi' },
      mockFetch as unknown as typeof fetch,
    );
    const body = JSON.parse(mockFetch.mock.calls[0][1].body as string) as { system: string };
    expect(body.system).toContain('Never claim or imply first-hand experience');
  });

  it('sends the request to the Mac app bridge and strips surrounding quotes', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: '"Congrats on shipping v1! What stack did you use?"' }],
      }),
    });

    const reply = await generateReply(
      {
        anthropicKeySaved: true,
        claudeModel: 'claude-3-5-haiku-latest',
        personaPrompt: 'Be authentic.',
        userBio: 'Building XRep.',
        niches: ['#buildinpublic'],
      },
      {
        authorHandle: 'builder',
        authorName: 'Builder',
        text: 'Shipped v1 today!',
      },
      mockFetch as unknown as typeof fetch,
    );

    expect(reply).toBe('congrats on shipping v1! what stack did you use?');
    expect(mockFetch).toHaveBeenCalledTimes(1);
    const [url, init] = mockFetch.mock.calls[0];
    // The request goes to the Mac app's bridge, which adds the key. The extension sends no key.
    expect(url).toBe('http://127.0.0.1:4789/claude/messages');
    expect(init.headers['x-api-key']).toBeUndefined();
    expect(init.headers['anthropic-dangerous-direct-browser-access']).toBeUndefined();
  });

  it('never forces a question, and tells Claude to SKIP numbers and comparison posts', async () => {
    const mockFetch = vi.fn().mockResolvedValue({ ok: true, json: async () => ({ content: [{ type: 'text', text: 'nice' }] }) });
    const config = { anthropicKeySaved: true, claudeModel: 'm', personaPrompt: 'p', userBio: 'b', niches: [] };
    const tweet = { authorHandle: 'a', authorName: 'A', text: 'shipped v1' };
    for (let i = 0; i < 4; i++) await generateReply(config, tweet, mockFetch as unknown as typeof fetch);
    for (const [, init] of mockFetch.mock.calls) {
      const body = JSON.parse(init.body);
      expect(body.messages[0].content).not.toMatch(/End this reply with ONE short, specific question/);
      expect(body.system).toMatch(/benchmark scores, prices, costs or a comparison[\s\S]*SKIP/);
    }
  });

  it('returns null when Claude returns SKIP for off-topic posts', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: 'SKIP' }],
      }),
    });

    const reply = await generateReply(
      {
        anthropicKeySaved: true,
        claudeModel: 'claude-haiku-4-5',
        personaPrompt: 'Be authentic.',
        userBio: '',
        niches: ['#buildinpublic'],
      },
      {
        authorHandle: 'random',
        authorName: 'Random',
        text: 'Enjoy this random poem pdf',
      },
      mockFetch as unknown as typeof fetch,
    );

    expect(reply).toBeNull();
  });

  it('returns error details when testApiKey fails', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: false,
      status: 401,
      statusText: 'Unauthorized',
      text: async () => 'Invalid API key',
    });

    const res = await testApiKey({}, 'claude-3-5-haiku-latest', mockFetch as unknown as typeof fetch);
    expect(res.ok).toBe(false);
    expect(res.message).toContain('401');
  });

  it('strips ngl and tbh anywhere in the generated reply', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: 'ngl this is cool, tho ngl it took awhile 🔥' }],
      }),
    });

    const reply = await generateReply(
      {
        anthropicKeySaved: true,
        claudeModel: 'claude-haiku-4-5',
        personaPrompt: 'Be casual.',
        userBio: '',
        niches: ['#buildinpublic'],
      },
      { authorHandle: 'dev', authorName: 'Dev', text: 'Shipped our new CLI tool today!' },
      mockFetch as unknown as typeof fetch,
      'build_in_public',
      3,
    );

    expect(reply).toBe('this is cool, tho it took awhile 🔥');
    const body = JSON.parse(mockFetch.mock.calls[0][1].body as string);
    expect(body.messages[0].content).toContain('high virality potential (3/3)');
  });

  it('generates daily post variations and falls back on error', async () => {
    const okFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: '"Building in tech— devs, founders, AI folks, let’s connect 🚀"' }],
      }),
    });
    const varied = await generateDailyPostVariation(
      { anthropicKeySaved: true, claudeModel: 'claude-haiku-4-5' },
      "If you're in tech— let's connect 🚀",
      okFetch as unknown as typeof fetch,
    );
    expect(varied).toBe('Building in tech— devs, founders, AI folks, let’s connect 🚀');

    const failFetch = vi.fn().mockResolvedValue({ ok: false, status: 500 });
    const fallback = await generateDailyPostVariation(
      { anthropicKeySaved: true, claudeModel: 'claude-haiku-4-5' },
      "If you're in tech— let's connect 🚀",
      failFetch as unknown as typeof fetch,
    );
    expect(fallback).toBe("If you're in tech— let's connect 🚀");
  });

  it('generates lowercase mention replies', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: '"Appreciate it! Happy to connect 🙌"' }],
      }),
    });

    const reply = await generateMentionReply(
      {
        anthropicKeySaved: true,
        claudeModel: 'claude-haiku-4-5',
        userBio: 'Building officekit.app from India.',
      },
      { authorHandle: 'alice', authorName: 'Alice', text: 'Hey! Love what you are building, let us connect!' },
      mockFetch as unknown as typeof fetch,
    );

    expect(reply).toBe('appreciate it! happy to connect 🙌');
  });

  it('skips hostile or "you are a bot" comments instead of answering them', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ content: [{ type: 'text', text: 'SKIP' }] }),
    });
    const reply = await generateMentionReply(
      { ...DEFAULT_CONFIG, anthropicKeySaved: true },
      { authorHandle: 'anragya_', authorName: 'A', text: 'stop generating responses with AI you dumb meat proxy' },
      mockFetch as unknown as typeof fetch,
    );
    expect(reply).toBeNull();
    const body = JSON.parse(mockFetch.mock.calls[0][1].body as string) as { system: string };
    expect(body.system).toContain('calls the user a bot or AI');
  });

  it('stops the praise + "curious if" + emoji template that got replies flagged as AI', () => {
    const prompt = buildSystemPrompt({ ...DEFAULT_CONFIG, userBio: 'building officekit.app' });
    expect(prompt).toContain('Do NOT use the "curious if');
    expect(prompt).toContain('Usually no emoji');
    expect(prompt).not.toContain('include 1-2 varied emojis');
  });

  it('generates X Premium product posts and 10 hooks from context', async () => {
    const postFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [
          {
            type: 'text',
            text: JSON.stringify({
              title: 'MV3 Passive GraphQL Interception',
              postText: 'Most Chrome extensions scrape the DOM and break.\n\nWe hooked window.fetch in MAIN world instead.',
            }),
          },
        ],
      }),
    });
    const post = await generateProductPost(
      { ...DEFAULT_CONFIG, anthropicKeySaved: true },
      'Repo xrep: added GraphQL interceptor',
      'morning_tech',
      'breakdown',
      [],
      postFetch as unknown as typeof fetch,
    );
    expect(post.title).toBe('MV3 Passive GraphQL Interception');
    expect(post.postText).toContain('MAIN world');

    const hookFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [
          {
            type: 'text',
            text: JSON.stringify(['Hook 1', 'Hook 2', 'Hook 3']),
          },
        ],
      }),
    });
    const hooks = await generateHooks(
      { ...DEFAULT_CONFIG, anthropicKeySaved: true },
      'Passive GraphQL interceptor',
      'breakdown',
      hookFetch as unknown as typeof fetch,
    );
    expect(hooks).toEqual(['Hook 1', 'Hook 2', 'Hook 3']);
  });
});

describe('Replies never post leaked notes or half a thought', () => {
  // The reply that went out on X on Dec 18 2026.
  const leaked =
    "this is a networking post, so a warm intro with the user's products. output format: single sentence, under 140 chars, all lowercase. i'm building officekit.app (mac app, one-time purchase) and easydp.in (dpdp compliance for indian smbs) 🚀 let me check the";

  const reply = (text: string, stop = 'end_turn') => ({ content: [{ type: 'text', text }], stop_reason: stop });

  it('flags the leaked reply and other notes-style text', () => {
    expect(looksLikeLeakedReasoning(leaked)).toBe(true);
    expect(looksLikeLeakedReasoning("Here's a reply: nice work")).toBe(true);
    expect(looksLikeLeakedReasoning('Draft: love this')).toBe(true);
    expect(looksLikeLeakedReasoning("i'll write something warm")).toBe(true);
  });

  it('lets ordinary replies through', () => {
    for (const ok of [
      'love this, shipping small beats shipping perfect',
      'let me know how the launch goes 🚀',
      'been there, the first 100 users are the hardest',
      "i'm building officekit.app, a one-time purchase mac app, so this hits home",
    ]) {
      expect(looksLikeLeakedReasoning(ok)).toBe(false);
      expect(finishedReplyText(reply(ok)).text).toBe(ok);
    }
  });

  it('skips a reply cut off at the token limit, an over-long one, and the leaked one', () => {
    expect(finishedReplyText(reply('great point, and', 'max_tokens')).text).toBeNull();
    expect(finishedReplyText(reply('a'.repeat(300))).text).toBeNull();
    expect(finishedReplyText(reply(leaked)).text).toBeNull();
  });

  it('generateReply returns null (no post) for the leaked reply', async () => {
    const mockFetch = vi.fn(async () => new Response(JSON.stringify(reply(leaked, 'max_tokens')), { status: 200 }));
    const out = await generateReply(
      { ...DEFAULT_CONFIG, anthropicKeySaved: true },
      { authorHandle: 'a', authorName: 'A', text: 'who wants to connect?' } as never,
      mockFetch as unknown as typeof fetch,
    );
    expect(out).toBeNull();
  });
});
