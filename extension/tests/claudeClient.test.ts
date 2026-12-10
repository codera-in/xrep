import { describe, expect, it, vi } from 'vitest';
import {
  buildSystemPrompt,
  generateDailyPostVariation,
  generateHooks,
  generateMentionReply,
  generateProductPost,
  generateReply,
  testApiKey,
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

  it('sends proper Anthropic headers and strips surrounding quotes', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        content: [{ type: 'text', text: '"Congrats on shipping v1! What stack did you use?"' }],
      }),
    });

    const reply = await generateReply(
      {
        anthropicApiKey: 'sk-ant-test',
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
    expect(url).toBe('https://api.anthropic.com/v1/messages');
    expect(init.headers['x-api-key']).toBe('sk-ant-test');
    expect(init.headers['anthropic-dangerous-direct-browser-access']).toBe('true');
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
        anthropicApiKey: 'sk-ant-test',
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

    const res = await testApiKey('bad-key', 'claude-3-5-haiku-latest', mockFetch as unknown as typeof fetch);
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
        anthropicApiKey: 'sk-ant-test',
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
      { anthropicApiKey: 'sk-ant-test', claudeModel: 'claude-haiku-4-5' },
      "If you're in tech— let's connect 🚀",
      okFetch as unknown as typeof fetch,
    );
    expect(varied).toBe('Building in tech— devs, founders, AI folks, let’s connect 🚀');

    const failFetch = vi.fn().mockResolvedValue({ ok: false, status: 500 });
    const fallback = await generateDailyPostVariation(
      { anthropicApiKey: 'sk-ant-test', claudeModel: 'claude-haiku-4-5' },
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
        anthropicApiKey: 'sk-ant-test',
        claudeModel: 'claude-haiku-4-5',
        userBio: 'Building officekit.app from India.',
      },
      { authorHandle: 'alice', authorName: 'Alice', text: 'Hey! Love what you are building, let us connect!' },
      mockFetch as unknown as typeof fetch,
    );

    expect(reply).toBe('appreciate it! happy to connect 🙌');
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
      { ...DEFAULT_CONFIG, anthropicApiKey: 'sk-ant-test' },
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
      { ...DEFAULT_CONFIG, anthropicApiKey: 'sk-ant-test' },
      'Passive GraphQL interceptor',
      'breakdown',
      hookFetch as unknown as typeof fetch,
    );
    expect(hooks).toEqual(['Hook 1', 'Hook 2', 'Hook 3']);
  });
});
