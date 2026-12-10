import type { ExtensionConfig, PostDriver, PostFormat, PostSlot, TweetCandidate } from '../shared/types';
import type { PostIntent } from './jevClient';

const ANTHROPIC_API_URL = 'https://api.anthropic.com/v1/messages';
const ANTHROPIC_VERSION = '2023-06-01';

export function buildSystemPrompt(
  config: Pick<ExtensionConfig, 'personaPrompt' | 'userBio' | 'niches'>,
): string {
  const parts: string[] = [config.personaPrompt.trim()];

  if (config.userBio.trim()) {
    parts.push(
      `About the user (use ONLY when relevant, especially on networking / "let's connect" / "what are you building" posts):\n${config.userBio.trim()}`,
    );
  }

  const nicheList = config.niches.length > 0 ? config.niches.join(', ') : 'tech, startups, coding, build in public';

  parts.push(
    `Relevance & Reply Rules:
1. First check if the post is genuinely about tech, software, AI, startups, SaaS, indie hacking, building in public, or builders connecting. Target niches: ${nicheList}.
2. If the post is not in English, or is off-topic (e.g., politics, poetry, random PDFs, crypto spam, sports, or lacks enough context to reply meaningfully), output ONLY the exact word: SKIP
3. If the post is a connection request, networking prompt, "let's connect", "drop your project", or "who's building what" post: write a warm, personalized intro mentioning what you're building / where you're from based on the user's bio above.
4. If the post is a regular relevant update, insight, opinion, or question: reply directly and specifically to the substance of the post. Do NOT force a self-intro or self-promotion if it doesn't fit naturally.
5. Always write ONLY in English, in all lowercase, include 1-2 varied emojis (avoid repeating the same emoji), vary your sentence openings (never use "ngl" or "tbh"), and occasionally include 1 small natural typo.
6. Keep the reply very short and punchy (1 sentence, max 140 characters). Output ONLY the reply text (or SKIP) with no surrounding quotes or preamble.`,
  );

  return parts.join('\n\n');
}

export async function generateReply(
  config: Pick<ExtensionConfig, 'anthropicApiKey' | 'claudeModel' | 'personaPrompt' | 'userBio' | 'niches'>,
  tweet: Pick<TweetCandidate, 'authorHandle' | 'authorName' | 'text'>,
  fetchFn: typeof fetch = fetch,
  detectedIntent?: PostIntent,
  viralityScore?: number,
): Promise<string | null> {
  if (!config.anthropicApiKey.trim()) {
    throw new Error('Anthropic API key is not configured.');
  }

  const system = buildSystemPrompt(config);
  const intentHint = detectedIntent ? `\nDetected post intent: ${detectedIntent}.` : '';
  const funHint =
    typeof viralityScore === 'number' && viralityScore >= 2
      ? `\nThis post has high virality potential (${viralityScore}/3) — make the reply extra witty, playful, and punchy!`
      : '\nKeep the tone light and a little fun.';
  const userMessage = `Post by ${tweet.authorName || tweet.authorHandle} (@${tweet.authorHandle}):\n"${tweet.text}"${intentHint}${funHint}\n\nWrite a natural reply:`;

  const response = await fetchFn(ANTHROPIC_API_URL, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-api-key': config.anthropicApiKey.trim(),
      'anthropic-version': ANTHROPIC_VERSION,
      'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'claude-haiku-4-5',
      max_tokens: 140,
      temperature: 0.85,
      system,
      messages: [{ role: 'user', content: userMessage }],
    }),
  });

  if (!response.ok) {
    const errText = await response.text().catch(() => '');
    throw new Error(`Claude API error (${response.status}): ${errText || response.statusText}`);
  }

  const data = (await response.json()) as {
    content?: Array<{ type: string; text?: string }>;
  };

  const raw = data.content?.find((c) => c.type === 'text')?.text?.trim() ?? '';
  if (!raw) {
    throw new Error('Claude API returned an empty reply.');
  }

  // Strip accidental surrounding quotes and enforce lowercase
  const cleaned = raw.replace(/^["']|["']$/g, '').trim();
  if (cleaned.toUpperCase() === 'SKIP') {
    return null;
  }
  const lower = cleaned
    .toLowerCase()
    .replace(/\b(ngl|tbh)\b[,\s]*/gi, '')
    .replace(/\s{2,}/g, ' ')
    .trim();
  return lower.length > 260 ? lower.slice(0, 257).trimEnd() + '...' : lower;
}

export async function generateDailyPostVariation(
  config: Pick<ExtensionConfig, 'anthropicApiKey' | 'claudeModel'>,
  template: string,
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  if (!config.anthropicApiKey.trim()) {
    return template;
  }

  const response = await fetchFn(ANTHROPIC_API_URL, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-api-key': config.anthropicApiKey.trim(),
      'anthropic-version': ANTHROPIC_VERSION,
      'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'claude-haiku-4-5',
      max_tokens: 120,
      temperature: 0.9,
      system:
        'You rewrite a short X (Twitter) networking check-in post so it keeps the exact same meaning and friendly energy while changing phrasing slightly each day so X does not flag it as duplicate spam. Keep it under 220 characters, 1-2 lines, and output ONLY the post text with no quotes.',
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

  const data = (await response.json()) as {
    content?: Array<{ type: string; text?: string }>;
  };
  const raw = data.content?.find((c) => c.type === 'text')?.text?.trim() ?? '';
  const cleaned = raw.replace(/^["']|["']$/g, '').trim();
  return cleaned && cleaned.length <= 260 ? cleaned : template;
}

export async function generateMentionReply(
  config: Pick<ExtensionConfig, 'anthropicApiKey' | 'claudeModel' | 'userBio'>,
  tweet: Pick<TweetCandidate, 'authorHandle' | 'authorName' | 'text'>,
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  if (!config.anthropicApiKey.trim()) {
    throw new Error('Anthropic API key is not configured.');
  }

  const bioPart = config.userBio.trim() ? `\nAbout you: ${config.userBio.trim()}` : '';
  const response = await fetchFn(ANTHROPIC_API_URL, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-api-key': config.anthropicApiKey.trim(),
      'anthropic-version': ANTHROPIC_VERSION,
      'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'claude-haiku-4-5',
      max_tokens: 100,
      temperature: 0.85,
      system: `You are replying back to someone who commented on or mentioned you on X (Twitter).${bioPart}
Rules:
- Reply warmly and naturally in English, all lowercase, 1 short sentence (max 140 chars).
- Include 1-2 varied emojis.
- If they introduced themselves or asked to connect / what you're building, acknowledge them and briefly share what you're building.
- Output ONLY the reply text with no quotes.`,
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

  const data = (await response.json()) as {
    content?: Array<{ type: string; text?: string }>;
  };
  const raw = data.content?.find((c) => c.type === 'text')?.text?.trim() ?? '';
  const cleaned = raw.replace(/^["']|["']$/g, '').trim().toLowerCase();
  if (!cleaned) throw new Error('Claude API returned an empty mention reply.');
  return cleaned.length > 260 ? cleaned.slice(0, 257).trimEnd() + '...' : cleaned;
}

export async function testApiKey(
  apiKey: string,
  model: string,
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; message: string }> {
  try {
    const response = await fetchFn(ANTHROPIC_API_URL, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        'x-api-key': apiKey.trim(),
        'anthropic-version': ANTHROPIC_VERSION,
        'anthropic-dangerous-direct-browser-access': 'true',
      },
      body: JSON.stringify({
        model: model || 'claude-haiku-4-5',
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
  config: Pick<ExtensionConfig, 'anthropicApiKey' | 'claudeModel'>,
  systemPrompt: string,
  userPrompt: string,
  maxTokens = 800,
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  if (!config.anthropicApiKey.trim()) {
    throw new Error('Missing Anthropic API key.');
  }
  const response = await fetchFn(ANTHROPIC_API_URL, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-api-key': config.anthropicApiKey.trim(),
      'anthropic-version': ANTHROPIC_VERSION,
      'anthropic-dangerous-direct-browser-access': 'true',
    },
    body: JSON.stringify({
      model: config.claudeModel || 'claude-haiku-4-5',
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
