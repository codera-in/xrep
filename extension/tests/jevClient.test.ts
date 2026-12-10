import { describe, expect, it, vi } from 'vitest';
import { evaluatePostWithJev, testJevApiKey } from '../src/background/jevClient';

describe('jevClient', () => {
  it('approves relevant tech/networking posts with high noul & quality', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        answers: {
          is_relevant: { noul: 0.92 },
          post_intent: { choice: 'networking', confidence: 0.88 },
          reply_quality: { score: 2, confidence: 0.85 },
          virality_potential: { score: 3, confidence: 0.82 },
        },
      }),
    });

    const res = await evaluatePostWithJev(
      'ts_test',
      { authorHandle: 'founder', authorName: 'Founder', text: "Who's building in public right now? Drop your product!" },
      ['#buildinpublic'],
      mockFetch as unknown as typeof fetch,
    );

    expect(res.relevant).toBe(true);
    expect(res.intent).toBe('networking');
    expect(res.virality).toBe(3);
    expect(res.summary).toContain('virality=3/3');
  });

  it('rejects off-topic or low-quality posts', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({
        answers: {
          is_relevant: { noul: 0.14 },
          post_intent: { choice: 'off_topic', confidence: 0.91 },
          reply_quality: { score: 0, confidence: 0.9 },
        },
      }),
    });

    const res = await evaluatePostWithJev(
      'ts_test',
      { authorHandle: 'poet', authorName: 'Poet', text: 'Enjoy this pdf poem' },
      ['#buildinpublic'],
      mockFetch as unknown as typeof fetch,
    );

    expect(res.relevant).toBe(false);
    expect(res.intent).toBe('off_topic');
  });

  it('tests Jev API key cleanly', async () => {
    const mockFetch = vi.fn().mockResolvedValue({
      ok: true,
      json: async () => ({ answers: { is_tech: { noul: 0.96 } } }),
    });
    const res = await testJevApiKey('ts_test', mockFetch as unknown as typeof fetch);
    expect(res.ok).toBe(true);
    expect(res.message).toContain('0.96');
  });
});
