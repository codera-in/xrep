import type { TweetCandidate } from '../shared/types';

/** Jev calls go through the Mac app's bridge, which adds the Jev key from the Keychain. */
function jevUrl(bridgeUrl: string): string {
  return `${bridgeUrl}/jev/systemone`;
}

export type PostIntent = 'networking' | 'build_in_public' | 'tech_discussion' | 'off_topic';

/**
 * At or above this, a post is mainly benchmarks, prices or a comparison between products, models or
 * tools. The owner has no data of their own to add, so a reply there is a guess dressed as an
 * opinion (Dec 17 2026: "if gpt-6.3 is fast enuf, that 3x cost gap wld crush claude's roi").
 */
export const DATA_POST_SKIP_AT = 0.6;

export interface JevEvaluation {
  relevant: boolean;
  /** Set when the post was skipped for being mainly numbers or a comparison. */
  dataPost: boolean;
  intent: PostIntent;
  noul: number;
  score: number;
  virality: number;
  confidence: number;
  summary: string;
}

interface JevApiResponse {
  answers?: {
    is_relevant?: { noul?: number };
    is_data_comparison?: { noul?: number };
    post_intent?: { choice?: PostIntent; confidence?: number };
    reply_quality?: { score?: number; confidence?: number };
    virality_potential?: { score?: number; confidence?: number };
  };
}

export async function evaluatePostWithJev(
  bridgeUrl: string,
  tweet: Pick<TweetCandidate, 'authorHandle' | 'authorName' | 'text'>,
  niches: string[],
  fetchFn: typeof fetch = fetch,
): Promise<JevEvaluation> {
  const nicheText = niches.length > 0 ? niches.join(', ') : '#buildinpublic, AI, SaaS, coding';
  const state = `Author: ${tweet.authorName} (@${tweet.authorHandle})\nTarget niches: ${nicheText}\nPost:\n${tweet.text}`;

  const response = await fetchFn(jevUrl(bridgeUrl), {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      model: 'jev-latest',
      state,
      questions: {
        is_relevant: {
          type: 'noul',
          instructions:
            'The post is written in English and is genuinely about tech, software, AI, startups, SaaS, indie hacking, building in public, or builders connecting — not non-English, off-topic, poetry, politics, crypto spam, or job postings.',
        },
        is_data_comparison: {
          type: 'noul',
          instructions:
            'The post is mainly built on benchmark scores, prices, costs or a comparison between products, AI models, tools or companies (for example "Model A scores 64.8 vs Model B 64.0 and costs 3x more"), so a good reply would need data of your own. NOT a builder sharing their own progress numbers (users, revenue, followers, a launch).',
        },
        post_intent: {
          type: 'choice',
          instructions: 'What kind of post is this',
          criteria: {
            networking: 'Asking to connect, drop what you are building, meet builders, or introduce yourself',
            build_in_public: 'Sharing progress, metrics, launches, struggles, or lessons from building a product',
            tech_discussion: 'Sharing an insight, opinion, tool, or question about tech, AI, SaaS, or coding',
            off_topic: 'Not related to tech/building, or lacks enough context to reply meaningfully',
          },
        },
        reply_quality: {
          type: 'score',
          instructions: 'How good an opportunity this post is for a thoughtful, conversation-starting reply',
          criteria: [
            'Poor: vague, link-only, spammy, or nothing meaningful to respond to',
            'Okay: somewhat clear and replyable',
            'Strong: specific, relatable, or invites genuine discussion',
          ],
        },
        virality_potential: {
          type: 'score',
          instructions: 'How much engagement and virality potential this post has on X',
          criteria: [
            'Low: dry, overly niche, or unlikely to get replies',
            'Medium: solid relatable point or useful share',
            'High: strong hook, hot take, or playful/fun energy',
            'Viral: massive broad-appeal story, drama, or memeable take likely to blow up',
          ],
        },
      },
    }),
  });

  if (!response.ok) {
    const errText = await response.text().catch(() => '');
    throw new Error(`Jev API error (${response.status}): ${errText || response.statusText}`);
  }

  const data = (await response.json()) as JevApiResponse;
  const noul = data.answers?.is_relevant?.noul ?? 0;
  const intent = data.answers?.post_intent?.choice ?? 'off_topic';
  const confidence = data.answers?.post_intent?.confidence ?? 0;
  const score = data.answers?.reply_quality?.score ?? 0;
  const virality = data.answers?.virality_potential?.score ?? 0;

  const dataNoul = data.answers?.is_data_comparison?.noul ?? 0;
  const dataPost = dataNoul >= DATA_POST_SKIP_AT;

  const relevant = noul >= 0.55 && intent !== 'off_topic' && score >= 1 && !dataPost;
  const summary = `Jev: noul=${noul.toFixed(2)}, intent=${intent} (${Math.round(confidence * 100)}%), quality=${score}/2, virality=${virality}/3${dataPost ? `, numbers/comparison post=${dataNoul.toFixed(2)} (skipped)` : ''}`;

  return { relevant, dataPost, intent, noul, score, virality, confidence, summary };
}

export async function testJevApiKey(
  bridgeUrl: string,
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; message: string }> {
  try {
    const response = await fetchFn(jevUrl(bridgeUrl), {
      method: 'POST',
      signal: AbortSignal.timeout(12000),
      headers: {
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        model: 'jev-latest',
        state: 'Just launched our SaaS MVP for indie hackers! #buildinpublic',
        questions: {
          is_tech: {
            type: 'noul',
            instructions: 'The post is about tech, SaaS, or building in public.',
          },
        },
      }),
    });

    if (!response.ok) {
      const errText = await response.text().catch(() => '');
      return { ok: false, message: `HTTP ${response.status}: ${errText || response.statusText}` };
    }

    const data = (await response.json()) as { answers?: { is_tech?: { noul?: number } } };
    const noul = data.answers?.is_tech?.noul;
    return {
      ok: true,
      message: `Connected to Jev (test noul=${typeof noul === 'number' ? noul.toFixed(2) : 'ok'}).`,
    };
  } catch (err) {
    return { ok: false, message: err instanceof Error ? err.message : String(err) };
  }
}
