import {
  addToPostQueue,
  ensureTodayStats,
  getConfig,
  getFollowerTrackerState,
  getLogs,
  saveStudioAgentReport,
} from '../shared/storage';
import type {
  BridgeContext,
  ExtensionConfig,
  PostFormat,
  QueuedPost,
  StudioAgentId,
  StudioAgentReport,
  StudioReportItem,
  TweetCandidate,
} from '../shared/types';
import {
  POST_FORMAT_META,
  callAnthropicText,
  generateHooks,
  generateProductPost,
} from './claudeClient';

export async function fetchBridgeContext(
  bridgeUrl: string,
  days = 3,
  fetchFn: typeof fetch = fetch,
): Promise<BridgeContext | null> {
  const base = (bridgeUrl || '').trim().replace(/\/+$/, '');
  if (!base) return null;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 2500);
  try {
    const res = await fetchFn(`${base}/context?days=${days}`, { signal: controller.signal });
    if (!res.ok) return null;
    const data = (await res.json()) as Partial<BridgeContext>;
    if (!data || !Array.isArray(data.repos)) return null;
    return {
      repos: data.repos,
      claudeHighlights: Array.isArray(data.claudeHighlights) ? data.claudeHighlights : [],
      generatedAt: typeof data.generatedAt === 'number' ? data.generatedAt : Date.now(),
    };
  } catch {
    return null;
  } finally {
    clearTimeout(timer);
  }
}

export async function testBridgeConnection(
  bridgeUrl: string,
  fetchFn: typeof fetch = fetch,
): Promise<{ ok: boolean; message: string }> {
  const base = (bridgeUrl || '').trim().replace(/\/+$/, '');
  if (!base) return { ok: false, message: 'Bridge URL is empty.' };
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 2500);
  try {
    const res = await fetchFn(`${base}/health`, { signal: controller.signal });
    if (!res.ok) return { ok: false, message: `Bridge HTTP ${res.status}` };
    const data = (await res.json()) as { ok?: boolean; reposFound?: number; sessionsFound?: number };
    return {
      ok: Boolean(data.ok),
      message: `Bridge online: ${data.reposFound ?? 0} repos, ${data.sessionsFound ?? 0} recent Claude sessions.`,
    };
  } catch {
    return { ok: false, message: 'Bridge offline. Run "npm run bridge" in /Users/sedhu/Work/xrep.' };
  } finally {
    clearTimeout(timer);
  }
}

export function composeContextSummary(
  config: ExtensionConfig,
  bridgeCtx: BridgeContext | null,
): { text: string; sourceLabel: string } {
  const parts: string[] = [];
  const sources: string[] = [];

  if (config.productPosts?.productsText?.trim()) {
    parts.push(`Products I'm Building:\n${config.productPosts.productsText.trim()}`);
    sources.push('Product Briefs');
  }
  if (config.productPosts?.manualNotes?.trim()) {
    parts.push(`Manual Session & Dev Notes:\n${config.productPosts.manualNotes.trim()}`);
    sources.push('Manual Notes');
  }
  if (bridgeCtx) {
    if (bridgeCtx.repos.length > 0) {
      const repoLines = bridgeCtx.repos
        .map((r) => `- ${r.name} [${r.techStack.join(', ')}]: ${r.recentCommits.slice(0, 5).join(' | ')}`)
        .join('\n');
      parts.push(`Recent Git Commits:\n${repoLines}`);
      sources.push(`Git (${bridgeCtx.repos.length} repos)`);
    }
    if (bridgeCtx.claudeHighlights.length > 0) {
      parts.push(
        `Recent Claude Session Highlights:\n${bridgeCtx.claudeHighlights
          .slice(0, 6)
          .map((h) => `- ${h}`)
          .join('\n')}`,
      );
      sources.push(`Claude (${bridgeCtx.claudeHighlights.length})`);
    }
  }
  if (parts.length === 0 && config.userBio.trim()) {
    parts.push(`Builder Bio:\n${config.userBio.trim()}`);
    sources.push('Bio');
  }

  return {
    text: parts.join('\n\n') || 'Indie software builder shipping developer tools and AI products in public.',
    sourceLabel: sources.join(' + ') || 'Default Bio',
  };
}

export async function runHookLab(
  idea: string,
  format: PostFormat,
  useBridge: boolean,
): Promise<{ ok: boolean; hooks?: string[]; message: string }> {
  const config = await getConfig();
  if (!config.anthropicApiKey.trim()) {
    return { ok: false, message: 'Missing Anthropic API key.' };
  }
  const bridgeCtx = useBridge ? await fetchBridgeContext(config.productPosts?.bridgeUrl ?? '') : null;
  const { text: ctxText } = composeContextSummary(config, bridgeCtx);
  const combined = [idea.trim() ? `Idea / Topic:\n${idea.trim()}` : '', ctxText].filter(Boolean).join('\n\n');

  const hooks = await generateHooks(config, combined, format);
  const report: StudioAgentReport = {
    agentId: 'hook_lab',
    updatedAt: Date.now(),
    summary: `10 ${POST_FORMAT_META[format].label} hooks (${POST_FORMAT_META[format].driver})`,
    items: hooks.map((h, idx) => ({
      title: `Hook #${idx + 1}`,
      detail: h,
      hookText: h,
      format,
    })),
  };
  await saveStudioAgentReport('hook_lab', report);
  return { ok: true, hooks, message: `Generated ${hooks.length} hooks.` };
}

export async function expandHookToPost(
  hookText: string,
  format: PostFormat,
  idea?: string,
): Promise<{ ok: boolean; post?: QueuedPost; message: string }> {
  const config = await getConfig();
  if (!config.anthropicApiKey.trim()) {
    return { ok: false, message: 'Missing Anthropic API key.' };
  }
  const bridgeCtx = await fetchBridgeContext(config.productPosts?.bridgeUrl ?? '');
  const { text: ctxText, sourceLabel } = composeContextSummary(config, bridgeCtx);
  const fullContext = [
    `Use this exact opening hook:\n"${hookText.trim()}"`,
    idea?.trim() ? `Additional idea:\n${idea.trim()}` : '',
    ctxText,
  ]
    .filter(Boolean)
    .join('\n\n');

  const generated = await generateProductPost(config, fullContext, 'on_demand', format);
  const meta = POST_FORMAT_META[format];
  const queued: QueuedPost = {
    id: crypto.randomUUID(),
    createdAt: Date.now(),
    slot: 'on_demand',
    format,
    driver: meta.driver,
    title: generated.title,
    postText: generated.postText,
    sourceSummary: `Hook Lab · ${sourceLabel}`,
  };
  await addToPostQueue(queued);
  return { ok: true, post: queued, message: `Added "${queued.title}" to Post Drafts Queue.` };
}

export async function runStudioAgentWithCandidates(
  agentId: StudioAgentId,
  scanUrlFn?: (url: string) => Promise<TweetCandidate[]>,
): Promise<{ ok: boolean; report?: StudioAgentReport; message: string }> {
  const config = await getConfig();
  if (!config.anthropicApiKey.trim() && agentId !== 'reply_radar') {
    return { ok: false, message: 'Missing Anthropic API key.' };
  }

  if (agentId === 'hook_lab') {
    const res = await runHookLab('', 'breakdown', true);
    return { ok: res.ok, message: res.message };
  }

  if (agentId === 'analytics_coach') {
    const [stats, tracker, logs, bridgeCtx] = await Promise.all([
      ensureTodayStats(config),
      getFollowerTrackerState(),
      getLogs(),
      fetchBridgeContext(config.productPosts?.bridgeUrl ?? ''),
    ]);
    const latestDiff = tracker.history[0];
    const recentSent = logs.filter((l) => l.outcome === 'sent').slice(0, 10);
    const { text: ctxText } = composeContextSummary(config, bridgeCtx);

    const prompt = [
      `Today's Stats: replies=${stats.repliesSent}/${stats.todayTarget}, handshakes=${stats.handshakesSent}/${config.handshake.dailyTarget}, mentions=${stats.mentionRepliesSent}, followBacks=${stats.followBacksSent}, posts=${stats.productPostsSent ?? 0}/2.`,
      `Triggers today: ${JSON.stringify(stats.triggerCounts ?? {})}`,
      latestDiff
        ? `Follower diff (${latestDiff.date}): +${latestDiff.newFollowers.length} new, -${latestDiff.unfollowers.length} unfollowed (${latestDiff.totalCount} total).`
        : 'No follower diff synced yet.',
      recentSent.length > 0
        ? `Recent replies:\n${recentSent.map((l) => `- @${l.authorHandle} (${l.niche}): "${l.replyText}"`).join('\n')}`
        : 'No replies sent today.',
      `Builder context:\n${ctxText}`,
    ].join('\n\n');

    const raw = await callAnthropicText(
      config,
      'You are an X growth coach. Summarize today\'s winners, flops, and give 2 concrete post angles for tomorrow (1 Morning Technical Breakdown, 1 Evening Build-in-Public Log). Return JSON: {"summary":"1-2 sentences","items":[{"title":"...","detail":"..."}]}',
      prompt,
      700,
    );
    const report = parseStudioReport('analytics_coach', raw, 'Daily debrief & tomorrow plan');
    await saveStudioAgentReport('analytics_coach', report);
    return { ok: true, report, message: 'Analytics Coach debrief ready.' };
  }

  // Timeline-backed agents: researcher, post_mortem, news_radar, reply_radar
  const targetUrl =
    agentId === 'post_mortem' && config.xHandle?.trim()
      ? `https://x.com/${config.xHandle.trim().replace(/^@/, '')}`
      : 'https://x.com/home';
  const candidates = scanUrlFn ? await scanUrlFn(targetUrl) : [];

  if (agentId === 'reply_radar') {
    const tracker = await getFollowerTrackerState();
    const mySize = tracker.snapshot.length || 300;
    const min2x = Math.max(200, mySize * 2);
    const max10x = Math.max(2000, mySize * 10);
    const sorted = [...candidates]
      .sort((a, b) => {
        const aInBand = a.authorFollowers && a.authorFollowers >= min2x && a.authorFollowers <= max10x ? 1 : 0;
        const bInBand = b.authorFollowers && b.authorFollowers >= min2x && b.authorFollowers <= max10x ? 1 : 0;
        if (aInBand !== bInBand) return bInBand - aInBand;
        return b.likeCount - a.likeCount;
      })
      .slice(0, 10);

    const report: StudioAgentReport = {
      agentId: 'reply_radar',
      updatedAt: Date.now(),
      summary: `${sorted.length} fresh posts (targeting 2–10x your ~${mySize} followers).`,
      items: sorted.map((t) => ({
        title: `@${t.authorHandle}${t.authorFollowers ? ` (${t.authorFollowers.toLocaleString()} followers)` : ''} · ${t.likeCount} likes`,
        detail: t.text.slice(0, 180),
        url: t.url,
      })),
    };
    await saveStudioAgentReport('reply_radar', report);
    return { ok: true, report, message: `Reply Radar found ${sorted.length} posts.` };
  }

  const topTweets = [...candidates]
    .sort((a, b) => b.likeCount + b.replyCount * 2 - (a.likeCount + a.replyCount * 2))
    .slice(0, 8);

  const agentPromptMap: Record<'researcher' | 'post_mortem' | 'news_radar', string> = {
    researcher:
      'Pick up to 5 posts that took off and explain WHY each worked + how an indie builder can adapt the angle. Return JSON: {"summary":"...","items":[{"title":"@handle — angle","detail":"why it worked + topic idea","url":"..."}]}',
    post_mortem:
      'Compare these recent posts/replies from the builder (and/or top timeline posts), highlight what worked vs flopped, and name ONE concrete thing to fix today. Return JSON: {"summary":"One thing to fix today: ...","items":[{"title":"...","detail":"...","url":"..."}]}',
    news_radar:
      'Identify up to 4 timely/breaking tech or indie-builder discussions worth posting about right now while still fresh. Return JSON: {"summary":"...","items":[{"title":"...","detail":"post angle while it is still news","url":"..."}]}',
  };

  const tweetDump =
    topTweets.length > 0
      ? topTweets
          .map((t) => `- @${t.authorHandle} (${t.likeCount} likes, ${t.replyCount} replies) ${t.url}: "${t.text.slice(0, 220)}"`)
          .join('\n')
      : 'No live tweets scraped; use builder bio/context to suggest timely angles.';

  const raw = await callAnthropicText(
    config,
    agentPromptMap[agentId],
    `Builder bio: ${config.userBio || 'Indie builder'}\n\nPosts:\n${tweetDump}`,
    750,
  );
  const report = parseStudioReport(agentId, raw, `${agentId} update`);
  await saveStudioAgentReport(agentId, report);
  return { ok: true, report, message: `${agentId} report updated.` };
}

function parseStudioReport(
  agentId: StudioAgentId,
  raw: string,
  fallbackSummary: string,
): StudioAgentReport {
  const cleaned = raw.replace(/^```(?:json)?\s*|\s*```$/g, '').trim();
  try {
    const parsed = JSON.parse(cleaned) as {
      summary?: string;
      items?: StudioReportItem[];
    };
    if (parsed && (parsed.summary || Array.isArray(parsed.items))) {
      return {
        agentId,
        updatedAt: Date.now(),
        summary: (parsed.summary || fallbackSummary).trim(),
        items: Array.isArray(parsed.items) ? parsed.items.slice(0, 10) : [],
      };
    }
  } catch {
    // fallback plain text
  }
  return {
    agentId,
    updatedAt: Date.now(),
    summary: cleaned.slice(0, 300) || fallbackSummary,
    items: [],
  };
}
