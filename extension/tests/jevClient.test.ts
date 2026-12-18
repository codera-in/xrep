import { describe, expect, it, vi } from 'vitest';
import { DATA_POST_SKIP_AT, evaluatePostWithJev, testJevApiKey } from '../src/background/jevClient';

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

  it('skips a benchmark / price comparison post even when it is on topic and replyable', async () => {
    const answers = (dataNoul: number) => ({
      ok: true,
      json: async () => ({
        answers: {
          is_relevant: { noul: 0.9 },
          is_data_comparison: { noul: dataNoul },
          post_intent: { choice: 'tech_discussion', confidence: 0.9 },
          reply_quality: { score: 2, confidence: 0.8 },
        },
      }),
    });
    // The Dec 17 post: "Claude Fable 5.2 scores 1.25% higher than GPT-6.3 Astra… costs 333% more per task".
    const post = { authorHandle: '11pmdev', authorName: 'elevenpmdev', text: 'Claude Fable 5.2: 64.8 · $26.54/task\nGPT-6.3 Astra: 64.0 · $6.13/task' };
    const fetchData = vi.fn().mockResolvedValue(answers(0.93));
    const skipped = await evaluatePostWithJev('b', post, [], fetchData as unknown as typeof fetch);
    expect(skipped.relevant).toBe(false);
    expect(skipped.dataPost).toBe(true);
    expect(skipped.summary).toContain('numbers/comparison post');
    // Asked in the same Jev call: no extra request.
    expect(fetchData).toHaveBeenCalledTimes(1);
    expect(JSON.parse(fetchData.mock.calls[0][1].body).questions.is_data_comparison.instructions).toContain('NOT a builder sharing their own progress numbers');

    // A builder's own numbers (just under the line) still get a reply.
    const kept = await evaluatePostWithJev('b', post, [], vi.fn().mockResolvedValue(answers(DATA_POST_SKIP_AT - 0.01)) as unknown as typeof fetch);
    expect(kept.relevant).toBe(true);
    expect(kept.dataPost).toBe(false);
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
