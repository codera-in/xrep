import { bridgeUrlFor } from '../shared/bridge';
import type { ExtensionConfig, PostDriver, PostFormat, PostSlot, TweetCandidate } from '../shared/types';
import type { PostIntent } from './jevClient';

/** Claude calls go through the Mac app's bridge, which adds the key from the Keychain. */
function claudeUrl(config: Pick<ExtensionConfig, 'productPosts'>): string {
  return `${bridgeUrlFor(config)}/claude/messages`;
}

/** Replies post as the owner, so they may never invent experience the owner does not have. */
export const HONESTY_RULE =
  'Never claim or imply first-hand experience the user does not have: no "works crazy well", "in my experience", "we did", "i tried", and no confident verdicts on tactics, tools, channels or results that are not in their experience. Opinions must come from what they have actually done; otherwise stay curious and modest. Never invent facts about the user or their products: no customers, users, support stories, numbers, revenue, launches or events that are not written in their experience above. A product may be named and described only as the experience describes it.';

import { NATURAL_STYLE_RULE } from '../shared/replyStyle';
export { NATURAL_STYLE_RULE };

/** Comments that call out automation or are hostile get no reply: answering proves their point. */
export const HOSTILE_SKIP_RULE =
  'If the comment is hostile, mocking, insulting, calls the user a bot or AI, complains about automated or AI replies, or is spam, output ONLY the exact word: SKIP';

/** On connection posts the owner's products get named, with their sites, so people can find them. */
export const PRODUCTS_RULE =
  'Name the products listed in the user\'s experience, each with its site written plainly as text (like example.com, no https:// and no other links), and only those products.';

export function buildSystemPrompt(
  config: Pick<ExtensionConfig, 'personaPrompt' | 'userBio' | 'niches'>,
): string {
  const parts: string[] = [config.personaPrompt.trim()];

  parts.push(
    `What the user has actually done and knows (the ONLY experience a reply may draw on):\n${config.userBio.trim() || '(nothing given; claim no experience at all)'}`,
  );

  const nicheList = config.niches.length > 0 ? config.niches.join(', ') : 'tech, startups, coding, build in public';

  parts.push(
    `Relevance & Reply Rules:
1. First check if the post is genuinely about tech, software, AI, startups, SaaS, indie hacking, building in public, or builders connecting. Target niches: ${nicheList}.
2. If the post is not in English, or is off-topic (e.g., politics, poetry, random PDFs, crypto spam, sports, or lacks enough context to reply meaningfully), output ONLY the exact word: SKIP
3. If the post is a connection request, networking prompt, "let's connect", "drop your project", or "who's building what" post: write a warm, personalized intro mentioning what you're building / where you're from based on the user's experience above. ${PRODUCTS_RULE}
4. If the post is a regular relevant update, insight, opinion, or question: reply only if the user can genuinely relate to it from the experience above, and reply to the substance of the post. Do NOT force a self-intro or self-promotion.
5. ${HONESTY_RULE}
6. If the post is mainly about something outside the user's experience (a tactic, channel, tool, market or result they have not worked with), output ONLY the exact word: SKIP. Do not cover the gap with a confident opinion or a question tacked onto one.
6b. If the post is mainly benchmark scores, prices, costs or a comparison between products, AI models, tools or companies, output ONLY the exact word: SKIP. The user has no data of their own on it, and a take on someone else's numbers is a guess. (A builder sharing their own progress numbers is fine.)
7. Always write ONLY in English, in all lowercase, never use "ngl" or "tbh", and occasionally include 1 small natural typo. ${NATURAL_STYLE_RULE}
8. Keep the reply very short and punchy (1 sentence, max 140 characters). Output ONLY the reply text (or SKIP) with no surrounding quotes or preamble.`,
  );

  return parts.join('\n\n');
}

// No forced questions: the owner found them random (Dec 17 2026). A question comes only when the
// reply style rule finds one precise question about a detail in the post.
/** Longest reply XRep posts. A longer one is skipped, never cut: a cut reply posted half a thought. */
export const MAX_REPLY_CHARS = 260;

/**
 * Phrases that only appear when the model writes its notes or instructions instead of a reply.
 * On Dec 18 2026 a reply went out reading "this is a networking post, so a warm intro … output
 * format: single sentence, under 140 chars, all lowercase … let me check the…".
 */
const LEAK_PATTERNS: RegExp[] = [
  /\boutput (format|only)\b/i,
  /\ball lower ?case\b/i,
  /\b(under|max(imum)?|at most|below) \d+ ?(char|character|word)s?\b/i,
  /\b\d+ ?(chars|characters)\b/i,
  /\bthe user('s)?\b/i,
  /\bsystem prompt\b/i,
  /\b(instructions?|guidelines?|persona)\s*:/i,
  /\brules?\s*:/i,
  /\blet me (check|think|write|draft|craft|try|see|look|figure|start|re-?read|consider)\b/i,
  /\bi('ll| will| need to| should) (write|draft|craft|reply|respond|keep it|make it|check)\b/i,
  /\b(draft|reply|response|answer|tweet|post)\s*:/i,
  /\bhere('s| is) (a|the|my) (reply|response|draft|tweet|post)\b/i,
  /^(this|it) is an? (networking|reply|mention|comment|post|question|tweet)\b/i,
  /\bso (a|the) (warm|short|friendly|playful) (intro|reply|response)\b/i,
];

/** True when the text reads like the model's notes or instructions rather than a reply. */
export function looksLikeLeakedReasoning(text: string): boolean {
  return LEAK_PATTERNS.some((p) => p.test(text));
}

type ClaudeResponse = { content?: Array<{ type: string; text?: string }>; stop_reason?: string };

/**
 * The reply text when it is finished, short enough and free of leaked notes; otherwise null with
 * the reason. Callers skip the post on null.
 */
export function finishedReplyText(data: ClaudeResponse): { text: string | null; why?: string } {
  const raw = (data.content ?? [])
    .filter((c) => c.type === 'text')
    .map((c) => c.text ?? '')
    .join('')
    .trim();
  if (!raw) return { text: null, why: 'empty reply' };
  if (data.stop_reason === 'max_tokens') return { text: null, why: 'reply was cut off at the token limit' };
  const cleaned = raw.replace(/^["']|["']$/g, '').trim();
  if (looksLikeLeakedReasoning(cleaned)) return { text: null, why: 'reply read like notes, not a reply' };
  if (cleaned.length > MAX_REPLY_CHARS) return { text: null, why: `reply was over ${MAX_REPLY_CHARS} characters` };
  return { text: cleaned };
}

const OUTPUT_ONLY_RULE =
  'Output ONLY the final reply text. No notes, plans, labels, quotes, reasoning or explanation before or after it.';

export async function generateReply(
  config: Pick<ExtensionConfig, 'anthropicKeySaved' | 'productPosts' | 'claudeModel' | 'personaPrompt' | 'userBio' | 'niches'>,
  tweet: Pick<TweetCandidate, 'authorHandle' | 'authorName' | 'text'>,
  fetchFn: typeof fetch = fetch,
  detectedIntent?: PostIntent,
  viralityScore?: number,
): Promise<string | null> {
  if (!config.anthropicKeySaved) {
    throw new Error('Anthropic API key is not configured.');
  }

  const system = buildSystemPrompt(config);
  const intentHint = detectedIntent ? `\nDetected post intent: ${detectedIntent}.` : '';
  const funHint =
    typeof viralityScore === 'number' && viralityScore >= 2
      ? `\nThis post has high virality potential (${viralityScore}/3) — keep the reply playful and punchy, but never at the cost of honesty.`
      : '\nKeep the tone light and a little fun.';
  const userMessage = `Post by ${tweet.authorName || tweet.authorHandle} (@${tweet.authorHandle}):\n"${tweet.text}"${intentHint}${funHint}\n\nWrite a natural reply:`;

  const response = await fetchFn(claudeUrl(config), {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'haiku',
      // Room to finish: at 140 a model that thought aloud was cut mid-sentence and posted.
      max_tokens: 400,
      system: `${system}\n${OUTPUT_ONLY_RULE}`,
      messages: [{ role: 'user', content: userMessage }],
    }),
  });

  if (!response.ok) {
    const errText = await response.text().catch(() => '');
    throw new Error(`Claude API error (${response.status}): ${errText || response.statusText}`);
  }

  const data = (await response.json()) as ClaudeResponse;
  const { text: cleaned, why } = finishedReplyText(data);
  if (!cleaned) {
    if (why === 'empty reply') throw new Error('Claude API returned an empty reply.');
    console.warn(`[XRep] reply skipped: ${why}`);
    return null;
  }
  if (cleaned.toUpperCase() === 'SKIP') {
    return null;
  }
  return cleaned
    .toLowerCase()
    .replace(/\b(ngl|tbh)\b[,\s]*/gi, '')
    .replace(/\s{2,}/g, ' ')
    .trim();
}

export async function generateDailyPostVariation(
  config: Pick<ExtensionConfig, 'anthropicKeySaved' | 'productPosts' | 'claudeModel'>,
  template: string,
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  if (!config.anthropicKeySaved) {
    return template;
  }

  const response = await fetchFn(claudeUrl(config), {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'haiku',
      max_tokens: 400,
      system:
        'You rewrite a short X (Twitter) networking check-in post so it keeps the exact same meaning and friendly energy while changing phrasing slightly each day so X does not flag it as duplicate spam. Never ask readers to like, reply, comment, follow, connect, repost or copy a link (X labels any such ask as engagement bait), and use no hashtags. Keep it under 220 characters, 1-2 lines. Output ONLY the final post text: no notes, plans, labels, quotes or reasoning.',
      messages: [
        {
          role: 'user',
          content: `Create one fresh natural variation of this daily check-in post:\n"${template}"`,
        },
      ],
    }),
  });

  if (!response.ok) {
    return template;
  }

  const data = (await response.json()) as ClaudeResponse;
  return finishedReplyText(data).text ?? template;
}

export async function generateMentionReply(
  config: Pick<ExtensionConfig, 'anthropicKeySaved' | 'productPosts' | 'claudeModel' | 'userBio'>,
  tweet: Pick<TweetCandidate, 'authorHandle' | 'authorName' | 'text'>,
  fetchFn: typeof fetch = fetch,
): Promise<string | null> {
  if (!config.anthropicKeySaved) {
    throw new Error('Anthropic API key is not configured.');
  }

  const bioPart = config.userBio.trim() ? `\nAbout you: ${config.userBio.trim()}` : '';
  const response = await fetchFn(claudeUrl(config), {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'haiku',
      max_tokens: 400,
      system: `You are replying back to someone who commented on or mentioned you on X (Twitter).${bioPart}
Rules:
- ${HOSTILE_SKIP_RULE}
- Otherwise reply warmly and naturally in English, all lowercase, 1 short sentence (max 140 chars).
- ${NATURAL_STYLE_RULE}
- If they introduced themselves or asked to connect / what you're building, acknowledge them and briefly share what you're building. ${PRODUCTS_RULE}
- ${HONESTY_RULE}
- ${OUTPUT_ONLY_RULE}`,
      messages: [
        {
          role: 'user',
          content: `Comment from ${tweet.authorName || tweet.authorHandle} (@${tweet.authorHandle}):\n"${tweet.text}"\n\nWrite a friendly reply back:`,
        },
      ],
    }),
  });

  if (!response.ok) {
    const errText = await response.text().catch(() => '');
    throw new Error(`Claude API error (${response.status}): ${errText || response.statusText}`);
  }

  const data = (await response.json()) as ClaudeResponse;
  const { text, why } = finishedReplyText(data);
  if (!text) {
    if (why === 'empty reply') throw new Error('Claude API returned an empty mention reply.');
    console.warn(`[XRep] mention reply skipped: ${why}`);
    return null;
  }
  const cleaned = text.toLowerCase();
  if (cleaned.replace(/[^a-z]/g, '') === 'skip') return null;
  return cleaned;
}

export async function testApiKey(
  config: Pick<ExtensionConfig, 'productPosts'>,
  model: string,
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; message: string }> {
  try {
    const response = await fetchFn(claudeUrl(config), {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
      },
      body: JSON.stringify({
        model: model || 'haiku',
        max_tokens: 12,
        messages: [{ role: 'user', content: 'Say "OK"' }],
      }),
    });

    if (!response.ok) {
      const errText = await response.text().catch(() => '');
      return { ok: false, message: `HTTP ${response.status}: ${errText || response.statusText}` };
    }

    return { ok: true, message: 'Connected to Claude Haiku successfully.' };
  } catch (err) {
    return { ok: false, message: err instanceof Error ? err.message : String(err) };
  }
}

export const POST_FORMAT_META: Record<
  PostFormat,
  { label: string; driver: PostDriver; guidance: string }
> = {
  breakdown: {
    label: 'Breakdown',
    driver: 'Bookmarks + Follows',
    guidance:
      'Write an X Premium long-form step-by-step technical breakdown (600-1600 chars) with a punchy opening hook, clean short paragraphs or numbered steps, concrete engineering details, and a crisp takeaway.',
  },
  build_in_public: {
    label: 'Build in Public',
    driver: 'Follows + Replies',
    guidance:
      'Write a build-in-public update (450-1200 chars) sharing real progress, numbers/lessons, what broke or surprised you, and a natural closing question.',
  },
  tutorial: {
    label: 'Tutorial / List',
    driver: 'Bookmarks + Follows',
    guidance:
      'Write a practical, save-worthy tutorial or bulleted list (600-1500 chars) developers/founders will bookmark immediately.',
  },
  hot_take: {
    label: 'Hot Take',
    driver: 'Replies',
    guidance:
      'Write a sharp, contrarian engineering or product take (180-450 chars) with a clear stance that sparks thoughtful replies without being rude.',
  },
  one_liner: {
    label: 'One-Liner',
    driver: 'Reposts',
    guidance:
      'Write a single sharp, quotable observation (under 200 chars) that builders immediately want to repost.',
  },
  question: {
    label: 'Question',
    driver: 'Replies',
    guidance:
      'Write a focused, specific builder question (150-350 chars) grounded in a real trade-off you just faced.',
  },
};

export async function callAnthropicText(
  config: Pick<ExtensionConfig, 'anthropicKeySaved' | 'productPosts' | 'claudeModel'>,
  systemPrompt: string,
  userPrompt: string,
  maxTokens = 800,
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  if (!config.anthropicKeySaved) {
    throw new Error('Missing Anthropic API key.');
  }
  const response = await fetchFn(claudeUrl(config), {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'haiku',
      max_tokens: maxTokens,
      system: systemPrompt,
      messages: [{ role: 'user', content: userPrompt }],
    }),
  });

  if (!response.ok) {
    const errText = await response.text().catch(() => '');
    throw new Error(`Claude API error (${response.status}): ${errText || response.statusText}`);
  }

  const data = (await response.json()) as {
    content?: Array<{ type: string; text?: string }>;
  };
  const text = data.content?.find((c) => c.type === 'text')?.text?.trim() ?? '';
  if (!text) throw new Error('Claude API returned empty text.');
  return text;
}

export async function generateProductPost(
  config: ExtensionConfig,
  contextText: string,
  slot: PostSlot,
  format: PostFormat,
  recentTitles: string[] = [],
  fetchFn: typeof fetch = fetch,
): Promise<{ title: string; postText: string }> {
  const meta = POST_FORMAT_META[format];
  const slotLabel =
    slot === 'morning_tech'
      ? 'Morning Technical / Architecture Post'
      : slot === 'evening_buildlog'
        ? 'Evening Build-in-Public Log'
        : 'On-Demand Product Post';

  const systemPrompt = [
    'You are ghostwriting an authentic X (Twitter) post for an indie software builder.',
    `Format: ${meta.label} (optimizes for ${meta.driver}).`,
    meta.guidance,
    'Rules: no hashtags, no AI clichés ("game changer", "let\'s dive in", "delve"), sound like a real builder sharing hard-won context. Never invent metrics or features not present in the context.',
    'Return ONLY valid JSON: {"title":"short 4-7 word angle label","postText":"the exact post ready to publish"}',
  ].join('\n');

  const avoidList = recentTitles.slice(0, 10).map((t) => `- ${t}`).join('\n');
  const userPrompt = [
    `Slot: ${slotLabel}`,
    config.userBio ? `Builder bio: ${config.userBio}` : '',
    `Context (products, git commits, Claude sessions, notes):\n${contextText}`,
    avoidList ? `Recent angles already posted (pick a fresh angle):\n${avoidList}` : '',
  ]
    .filter(Boolean)
    .join('\n\n');

  const raw = await callAnthropicText(config, systemPrompt, userPrompt, 900, fetchFn);
  const cleaned = raw.replace(/^```(?:json)?\s*|\s*```$/g, '').trim();
  try {
    const parsed = JSON.parse(cleaned) as { title?: string; postText?: string };
    if (parsed.postText?.trim()) {
      return {
        title: (parsed.title || meta.label).trim().slice(0, 80),
        postText: parsed.postText.trim(),
      };
    }
  } catch {
    // Fallback if model returned plain post text
  }
  return {
    title: `${meta.label} Draft`,
    postText: cleaned,
  };
}

export async function generateHooks(
  config: ExtensionConfig,
  ideaOrContext: string,
  format: PostFormat,
  fetchFn: typeof fetch = fetch,
): Promise<string[]> {
  const meta = POST_FORMAT_META[format];
  const systemPrompt = [
    `Generate 10 distinct, scroll-stopping opening hooks for X (${meta.label} format, optimizing for ${meta.driver}).`,
    'Each hook should be 1-2 punchy lines, specific, zero hashtags, zero AI clichés.',
    'Return ONLY a JSON array of 10 strings.',
  ].join('\n');

  const userPrompt = [
    config.userBio ? `Builder bio: ${config.userBio}` : '',
    `Idea / context:\n${ideaOrContext}`,
  ]
    .filter(Boolean)
    .join('\n\n');

  const raw = await callAnthropicText(config, systemPrompt, userPrompt, 700, fetchFn);
  const cleaned = raw.replace(/^```(?:json)?\s*|\s*```$/g, '').trim();
  try {
    const parsed = JSON.parse(cleaned);
    if (Array.isArray(parsed)) {
      const hooks = parsed.map((s) => String(s).trim()).filter(Boolean).slice(0, 10);
      if (hooks.length > 0) return hooks;
    }
  } catch {
    // Fallback: split numbered lines
  }
  return cleaned
    .split('\n')
    .map((l) => l.replace(/^\d+[.)]\s*/, '').trim())
    .filter(Boolean)
    .slice(0, 10);
}
