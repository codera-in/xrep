// @vitest-environment jsdom
import { readFileSync } from 'fs';
import { resolve } from 'path';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { followAuthorOnPage, followBackFromNotifications, postReply, publishStandalonePost } from '../src/content/interactor';
import { detectPageIssue, scrapeFollowerCount, scrapeMentions, scrapeTweets } from '../src/content/scraper';
import { DEFAULT_CONFIG } from '../src/shared/storage';

/** XRep reads a post for 8-20 s before replying; tests skip that wait. */
const QUICK_READ: [number, number] = [10, 20];

function makeVisible(el: HTMLElement) {
  Object.defineProperty(el, 'offsetParent', { get: () => document.body, configurable: true });
}

describe('DOM content scripts & UI', () => {
  beforeEach(() => {
    document.body.innerHTML = '';
    vi.restoreAllMocks();
    window.scrollBy = vi.fn();
    Element.prototype.scrollIntoView = vi.fn();
    Object.defineProperty(HTMLElement.prototype, 'innerText', {
      get() {
        return this.textContent ?? '';
      },
      configurable: true,
    });
    // Override PointerEvent so jsdom's strict UIEvent view check doesn't throw
    (globalThis as unknown as { PointerEvent: unknown }).PointerEvent = class extends Event {
      constructor(type: string, init?: EventInit) {
        super(type, init);
      }
    };
  });

  it('detects logged-out, challenge, and rate-limit banners', () => {
    document.body.innerHTML = `<a data-testid="loginButton">Log in</a>`;
    expect(detectPageIssue()?.reason).toBe('logged_out');

    document.body.innerHTML = `<div>Please confirm you are human (arkose)</div>`;
    expect(detectPageIssue()?.reason).toBe('challenge');

    document.body.innerHTML = `<div>Rate limit exceeded</div>`;
    expect(detectPageIssue()?.reason).toBe('rate_limited');

    document.body.innerHTML = `<div data-testid="SideNav_AccountSwitcher_Button"></div>`;
    expect(detectPageIssue()).toBeNull();
  });

  it('scrapes tweets, mentions, and follower counts from X DOM', async () => {
    // Old enough to pass the 5-minute rule, fresh enough for the age limit.
    const nowIso = new Date(Date.now() - 10 * 60_000).toISOString();
    document.body.innerHTML = `
      <div data-testid="SideNav_AccountSwitcher_Button"></div>
      <article data-testid="tweet">
        <div data-testid="User-Name"><span>Alice Dev</span></div>
        <a href="/alicedev/status/555"><time datetime="${nowIso}"></time></a>
        <div data-testid="tweetText">Just shipped our new TypeScript Chrome extension for builders 🚀</div>
        <div data-testid="like">14</div>
        <div data-testid="reply">2</div>
      </article>
      <a href="/alicedev/verified_followers"><span>4.2K Followers</span></a>
    `;

    const tweetsRes = await scrapeTweets(DEFAULT_CONFIG.filters, [], []);
    expect(tweetsRes.ok).toBe(true);
    if (tweetsRes.ok) {
      expect(tweetsRes.tweets.length).toBe(1);
      expect(tweetsRes.tweets[0].tweetId).toBe('555');
    }

    const mentionsRes = await scrapeMentions([], 24);
    expect(mentionsRes.ok).toBe(true);

    const followerRes = await scrapeFollowerCount('alicedev');
    expect(followerRes.ok).toBe(true);
    if (followerRes.ok) {
      expect(followerRes.followers).toBe(4200);
    }
  });

  it('posts replies, publishes standalone posts, and follows back in dry-run / live DOM', async () => {
    // Polyfill PointerEvent & DataTransfer & ClipboardEvent for jsdom
    if (typeof PointerEvent === 'undefined') {
      (globalThis as unknown as { PointerEvent: unknown }).PointerEvent = MouseEvent;
    }
    if (typeof DataTransfer === 'undefined') {
      (globalThis as unknown as { DataTransfer: unknown }).DataTransfer = class {
        private data: Record<string, string> = {};
        setData(k: string, v: string) { this.data[k] = v; }
        getData(k: string) { return this.data[k] ?? ''; }
      };
    }
    if (typeof ClipboardEvent === 'undefined') {
      (globalThis as unknown as { ClipboardEvent: unknown }).ClipboardEvent = class extends Event {
        clipboardData: unknown;
        constructor(type: string, init?: { bubbles?: boolean; cancelable?: boolean; clipboardData?: unknown }) {
          super(type, init);
          this.clipboardData = init?.clipboardData;
        }
      };
    }

    document.body.innerHTML = `
      <div data-testid="SideNav_AccountSwitcher_Button"></div>
      <article data-testid="tweet">
        <a href="/bob/status/777"></a>
        <button data-testid="reply"></button>
      </article>
      <div role="dialog">
        <div data-testid="tweetTextarea_0" contenteditable="true"></div>
        <button data-testid="tweetButtonInline">Reply</button>
      </div>
      <div data-testid="UserCell">
        <span>@charlie</span>
        <button aria-label="Follow @charlie">Follow</button>
      </div>
    `;

    const editor = document.querySelector('[data-testid="tweetTextarea_0"]') as HTMLElement;
    const replySendBtn = document.querySelector('[data-testid="tweetButtonInline"]') as HTMLButtonElement;
    const followBtn = document.querySelector('[aria-label="Follow @charlie"]') as HTMLButtonElement;
    makeVisible(replySendBtn);
    makeVisible(followBtn);

    editor.addEventListener('paste', () => {
      editor.textContent = 'awesome launch 🚀';
    });

    const postRes = await postReply('777', 'awesome launch 🚀', { minMs: 10, maxMs: 20 }, false, QUICK_READ);
    expect(postRes.ok).toBe(true);

    const dryReply = await postReply('777', 'awesome launch 🚀', { minMs: 10, maxMs: 20 }, true, QUICK_READ);
    expect(dryReply.ok).toBe(true);
  });

  it('publishes standalone posts and follows back in DOM', async () => {
    document.body.innerHTML = `
      <div data-testid="SideNav_AccountSwitcher_Button"></div>
      <div role="dialog">
        <div data-testid="tweetTextarea_0" contenteditable="true"></div>
        <button data-testid="tweetButton">Post</button>
      </div>
      <div data-testid="UserCell">
        <span>@dave</span>
        <button aria-label="Follow @dave">Follow</button>
      </div>
      <div data-testid="UserCell">
        <span>@charlie</span>
        <button aria-label="Follow back @charlie">Follow back</button>
      </div>
    `;
    const editor = document.querySelector('[data-testid="tweetTextarea_0"]') as HTMLElement;
    const postBtn = document.querySelector('[data-testid="tweetButton"]') as HTMLButtonElement;
    const followBtn = document.querySelector('[aria-label="Follow back @charlie"]') as HTMLButtonElement;
    // A plain "Follow" (a suggestion, not a follower) must never be clicked by follow-back.
    const suggestionBtn = document.querySelector('[aria-label="Follow @dave"]') as HTMLButtonElement;
    makeVisible(postBtn);
    makeVisible(followBtn);
    makeVisible(suggestionBtn);
    let suggestionClicked = false;
    suggestionBtn.addEventListener('click', () => {
      suggestionClicked = true;
    });
    editor.addEventListener('paste', () => {
      editor.textContent = 'awesome launch 🚀';
    });

    const pubRes = await publishStandalonePost('awesome launch 🚀', { minMs: 10, maxMs: 20 }, false);
    expect(pubRes.ok).toBe(true);

    // Premium posts run past 280 characters and must not be refused for length.
    const longPost = 'shipping a one-time purchase mac app instead of a subscription. '.repeat(6).trim();
    expect(longPost.length).toBeGreaterThan(280);
    const longRes = await publishStandalonePost(longPost, { minMs: 0, maxMs: 0 }, true);
    expect(longRes).toEqual({ ok: true });

    const followRes = await followBackFromNotifications(2, false);
    expect(followRes.ok).toBe(true);
    if (followRes.ok) {
      expect(followRes.followedHandles).toEqual(['charlie']);
    }
    expect(suggestionClicked).toBe(false);

    const followAuthorRes = await followAuthorOnPage('charlie', false);
    expect(followAuthorRes.ok).toBe(true);

    // Toast rate-limit handling
    document.body.innerHTML += `<div data-testid="toast">Rate limit exceeded</div>`;
    const toastPub = await publishStandalonePost('awesome launch 🚀', { minMs: 10, maxMs: 20 }, false);
    expect(toastPub.ok).toBe(false);
    const toastFollow = await followBackFromNotifications(1, false);
    expect(toastFollow.ok).toBe(false);

    // postReply with missing send button
    document.body.innerHTML = `
      <div data-testid="SideNav_AccountSwitcher_Button"></div>
      <article data-testid="tweet">
        <a href="/bob/status/777"></a>
        <button data-testid="reply"></button>
      </article>
      <div role="dialog">
        <div data-testid="tweetTextarea_0" contenteditable="true"></div>
      </div>
    `;
    const noBtnRes = await postReply('777', 'hi', { minMs: 10, maxMs: 20 }, false, QUICK_READ);
    expect(noBtnRes.ok).toBe(false);
  });

  it('handles not_found and length-mismatch guard', async () => {
    document.body.innerHTML = `
      <div data-testid="SideNav_AccountSwitcher_Button"></div>
      <div role="dialog">
        <div data-testid="tweetTextarea_0" contenteditable="true"></div>
      </div>
    `;
    const editor = document.querySelector('[data-testid="tweetTextarea_0"]') as HTMLElement;
    const notFound = await postReply('999999', 'hi', { minMs: 10, maxMs: 20 }, false, QUICK_READ);
    expect(notFound.ok).toBe(false);

    editor.addEventListener('paste', () => {
      editor.textContent = 'x'.repeat(290);
    }, { once: true });
    const tooLong = await publishStandalonePost('short', { minMs: 10, maxMs: 20 }, false);
    expect(tooLong.ok).toBe(false);
  });

  it('a page script left over from a reloaded XRep loads quietly instead of throwing', async () => {
    (globalThis as unknown as { chrome: unknown }).chrome = {};
    vi.resetModules();
    await expect(import('../src/content/index')).resolves.toBeDefined();
  });

  it('handles content/index.ts message listener', async () => {
    const listeners: Array<(m: unknown, s: unknown, sr: (r: unknown) => void) => boolean> = [];
    (globalThis as unknown as { chrome: unknown }).chrome = {
      runtime: {
        id: 'xrep-test',
        onMessage: { addListener: (fn: (m: unknown, s: unknown, sr: (r: unknown) => void) => boolean) => listeners.push(fn) },
      },
    };
    document.body.innerHTML = `<div data-testid="SideNav_AccountSwitcher_Button"></div>`;
    vi.resetModules();
    await import('../src/content/index');

    const dispatch = (msg: unknown) =>
      new Promise<unknown>((resolve) => {
        listeners[0](msg, {}, resolve);
      });

    const scanRes = (await dispatch({
      type: 'SCAN_TWEETS',
      filters: DEFAULT_CONFIG.filters,
      excludeTweetIds: [],
      cooldownHandles: [],
    })) as { ok: boolean };
    expect(scanRes.ok).toBe(true);

    const mentionsRes = (await dispatch({
      type: 'SCAN_MENTIONS',
      excludeTweetIds: [],
      maxAgeHours: 24,
    })) as { ok: boolean };
    expect(mentionsRes.ok).toBe(true);

    // Follows run on X only: this test page is not x.com, so they are refused.
    const followRes = (await dispatch({
      type: 'FOLLOW_BACK_FOLLOWERS',
      maxCount: 1,
      dryRun: true,
    })) as { ok: boolean; message: string };
    expect(followRes.ok).toBe(false);
    expect(followRes.message).toContain('X only');

    const followPageRes = (await dispatch({
      type: 'FOLLOW_ON_PAGE',
      handle: 'alice',
      dryRun: true,
    })) as { ok: boolean; message: string };
    expect(followPageRes.ok).toBe(false);
    expect(followPageRes.message).toContain('X only');

    // Follower scraping stays locked.
    const scanFollowersRes = (await dispatch({ type: 'SCAN_FOLLOWERS' })) as { ok: boolean; message: string };
    expect(scanFollowersRes.ok).toBe(false);
    expect(scanFollowersRes.message).toContain('Safe Copilot Mode');

    const followerCountRes = (await dispatch({
      type: 'GET_FOLLOWER_COUNT',
      handle: 'nobody',
    })) as { ok: boolean };
    expect(followerCountRes.ok).toBe(false);

    const postReplyRes = (await dispatch({
      type: 'POST_REPLY',
      tweetId: 'missing',
      replyText: 'hi',
      typingSpeed: { minMs: 10, maxMs: 20 },
      dryRun: true,
    })) as { ok: boolean };
    expect(postReplyRes.ok).toBe(false);

    const pubRes = (await dispatch({
      type: 'PUBLISH_POST',
      postText: 'hi',
      typingSpeed: { minMs: 10, maxMs: 20 },
      dryRun: true,
    })) as { ok: boolean };
    expect(pubRes.ok).toBe(false);
  });

  it('renders popup.ts and options.ts cleanly', async () => {
    const store: Record<string, unknown> = {
      xrep_queue: [
        {
          id: 'q1',
          createdAt: Date.now(),
          tweetId: '2',
          tweetUrl: 'https://x.com/b/status/2',
          authorHandle: 'b',
          tweetText: 'building in public!',
          replyText: 'nice!',
          niche: '#buildinpublic',
        },
        {
          id: 'q2',
          createdAt: Date.now(),
          tweetId: '3',
          tweetUrl: 'https://x.com/c/status/3',
          authorHandle: 'c',
          tweetText: 'ai startup!',
          replyText: 'cool!',
          niche: 'AI startup',
        },
      ],
      xrep_logs: [
        {
          id: 'l1',
          timestamp: Date.now(),
          tweetId: '1',
          tweetUrl: 'https://x.com/a/status/1',
          authorHandle: 'a',
          tweetSnippet: 'hi',
          replyText: 'hey 🚀',
          niche: '#buildinpublic',
          outcome: 'failed',
          filterDetails: 'Followers: 2,000',
          error: 'Sample error',
        },
      ],
    };
    (globalThis as unknown as { chrome: unknown }).chrome = {
      storage: {
        local: {
          get: async (keys: string | string[]) => {
            if (typeof keys === 'string') return keys in store ? { [keys]: store[keys] } : {};
            const out: Record<string, unknown> = {};
            for (const k of keys) if (k in store) out[k] = store[k];
            return out;
          },
          set: async (items: Record<string, unknown>) => Object.assign(store, items),
        },
      },
      runtime: {
        openOptionsPage: vi.fn(),
        onMessage: { addListener: vi.fn() },
        sendMessage: vi.fn().mockImplementation(async (msg: { type: string }) => {
          if (msg.type === 'GET_STATE') {
            return {
              config: DEFAULT_CONFIG,
              stats: {
                date: '2026-12-05',
                todayTarget: 25,
                repliesSent: 3,
                mentionRepliesSent: 1,
                followBacksSent: 2,
                status: 'idle',
                nextRunAt: Date.now() + 600_000,
              },
              logs: [
                {
                  id: 'l1',
                  timestamp: Date.now(),
                  tweetId: '1',
                  tweetUrl: 'https://x.com/a/status/1',
                  authorHandle: 'a',
                  tweetSnippet: 'hi',
                  replyText: 'hey 🚀',
                  niche: '#buildinpublic',
                  outcome: 'sent',
                  filterDetails: 'Followers: 2,000',
                },
              ],
              queue: [
                {
                  id: 'q1',
                  createdAt: Date.now(),
                  tweetId: '2',
                  tweetUrl: 'https://x.com/b/status/2',
                  authorHandle: 'b',
                  tweetText: 'building in public!',
                  replyText: 'nice!',
                  niche: '#buildinpublic',
                },
              ],
            };
          }
          return { ok: true, message: 'ok' };
        }),
      },
    };

    const popupHtml = readFileSync(resolve(__dirname, '../src/popup/popup.html'), 'utf-8');
    document.body.innerHTML = popupHtml.replace(/<script[\s\S]*?<\/script>/g, '');
    await import('../src/popup/popup');
    await new Promise((r) => setTimeout(r, 20));
    expect(document.getElementById('quotaText')?.textContent).toBe('3 / 25');
    (document.getElementById('enabledToggle') as HTMLInputElement).click();
    // Each track card has its own Run now; it sends that track and shows the result under the card.
    expect(document.getElementById('runNowBtn')).toBeNull();
    expect(document.querySelectorAll('[data-run-track]')).toHaveLength(5);
    (document.querySelector('[data-run-track="mentions"]') as HTMLButtonElement).click();
    await new Promise((r) => setTimeout(r, 20));
    const popupSend = (globalThis as unknown as { chrome: { runtime: { sendMessage: ReturnType<typeof vi.fn> } } }).chrome
      .runtime.sendMessage;
    expect(popupSend).toHaveBeenCalledWith({ type: 'RUN_TRACK_NOW', track: 'mentions' });
    expect(document.getElementById('runResult-mentions')?.textContent).toBe('ok');
    (document.getElementById('openOptionsBtn') as HTMLButtonElement).click();
    (document.getElementById('clearActivityBtn') as HTMLButtonElement).click();
    await new Promise((r) => setTimeout(r, 20));

    // The options page is only a link to the Mac app now. Its old form is gone.
    vi.resetModules();
    const optionsHtml = readFileSync(resolve(__dirname, '../src/options/options.html'), 'utf-8');
    document.body.innerHTML = optionsHtml.replace(/<script[\s\S]*?<\/script>/g, '');
    expect(document.getElementById('openStudioBtn')).not.toBeNull();
    expect(document.getElementById('apiKey')).toBeNull();
    await import('../src/options/open-studio');
    (document.getElementById('openStudioBtn') as HTMLButtonElement).click();
    await new Promise((r) => setTimeout(r, 30));

    // Render popup in running and paused_challenge states
    vi.resetModules();
    const sendMock = (globalThis as unknown as { chrome: { runtime: { sendMessage: ReturnType<typeof vi.fn> } } }).chrome.runtime.sendMessage;
    sendMock.mockResolvedValueOnce({
      config: { ...DEFAULT_CONFIG, enabled: true, mode: 'dry_run', anthropicKeySaved: false },
      stats: { date: '2026-12-05', todayTarget: 20, repliesSent: 0, mentionRepliesSent: 0, followBacksSent: 0, status: 'running', runProgress: 65, runStep: 'Testing...' },
      logs: [],
      queue: [],
    });
    document.body.innerHTML = popupHtml.replace(/<script[\s\S]*?<\/script>/g, '');
    await import('../src/popup/popup');
    await new Promise((r) => setTimeout(r, 20));
    expect(document.getElementById('livePercentText')?.textContent).toBe('65%');

    vi.resetModules();
    sendMock.mockResolvedValueOnce({
      config: {
        ...DEFAULT_CONFIG,
        enabled: false,
        mode: 'approval',
        anthropicKeySaved: true,
        handshake: { ...DEFAULT_CONFIG.handshake, enabled: true },
        dailyPost: { ...DEFAULT_CONFIG.dailyPost, enabled: true },
        engagement: { ...DEFAULT_CONFIG.engagement, replyToMentionsEnabled: true, followBackEnabled: true },
      },
      stats: {
        date: '2026-12-05',
        todayTarget: 20,
        repliesSent: 2,
        mentionRepliesSent: 1,
        followBacksSent: 3,
        handshakesSent: 4,
        lastRunAt: Date.now() - 600_000,
        lastHandshakeAt: Date.now() - 300_000,
        nextHandshakeAt: Date.now() + 900_000,
        lastDailyPostAt: Date.now() - 86_400_000,
        nextDailyPostAt: Date.now() + 3600_000,
        lastMentionAt: Date.now() - 120_000,
        nextMentionAt: Date.now() + 1200_000,
        lastFollowBackAt: Date.now() - 180_000,
        nextFollowBackAt: Date.now() + 1800_000,
        status: 'paused_challenge',
        statusMessage: 'CAPTCHA',
        nextRunAt: Date.now() + 7200_000,
      },
      logs: [
        { id: '1', timestamp: Date.now(), tweetId: '1', tweetUrl: 'https://x.com/a/1', authorHandle: 'a', tweetSnippet: 's', replyText: 'r', niche: 'n', outcome: 'queued' },
        { id: '2', timestamp: Date.now(), tweetId: '2', tweetUrl: 'https://x.com/b/2', authorHandle: 'b', tweetSnippet: 's', replyText: 'r', niche: 'n', outcome: 'failed' },
      ],
      queue: [],
    });
    document.body.innerHTML = popupHtml.replace(/<script[\s\S]*?<\/script>/g, '');
    await import('../src/popup/popup');
    await new Promise((r) => setTimeout(r, 20));
    expect(document.getElementById('alertBox')?.textContent).toBe('CAPTCHA');
    expect(document.getElementById('nextRunText')?.textContent).toBe('Paused');
    expect(document.getElementById('lastRunText')?.textContent).toContain('Last:');
    expect(document.getElementById('handshakeCountText')?.textContent).toBe('4 / 15');
    expect(document.getElementById('nextHandshakeText')?.textContent).toContain('Next:');
    expect(document.getElementById('lastCheckInText')?.textContent).toContain('Last:');
    expect(document.getElementById('mentionsStatusText')?.textContent).toContain('Next:');
    expect(document.getElementById('followBackStatusText')?.textContent).toContain('Next:');
  });

  it('extracts GraphQL payloads and merges intercepted follower counts & follower lists', async () => {
    const { extractGraphQLPayload } = await import('../src/content/interceptor');
    const timelinePayload = extractGraphQLPayload('https://x.com/i/api/graphql/abc/HomeTimeline', {
      data: {
        home: {
          home_timeline_urt: {
            instructions: [
              {
                entries: [
                  {
                    content: {
                      itemContent: {
                        tweet_results: {
                          result: {
                            core: {
                              user_results: {
                                result: {
                                  legacy: { screen_name: 'ApiBuilder', followers_count: 4200 },
                                },
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                ],
              },
            ],
          },
        },
      },
    });
    expect(timelinePayload).toEqual({
      kind: 'timeline',
      users: [{ handle: 'apibuilder', followers: 4200 }],
      followerHandles: [],
    });

    const followersPayload = extractGraphQLPayload('https://x.com/i/api/graphql/xyz/Followers', {
      data: {
        user: {
          result: {
            timeline: {
              timeline: {
                instructions: [
                  {
                    entries: [
                      {
                        content: {
                          itemContent: {
                            user_results: {
                              result: { legacy: { screen_name: 'ApiFollower', followers_count: 150 } },
                            },
                          },
                        },
                      },
                    ],
                  },
                ],
              },
            },
          },
        },
      },
    });
    expect(followersPayload).toEqual({
      kind: 'followers',
      users: [{ handle: 'apifollower', followers: 150 }],
      followerHandles: ['ApiFollower'],
    });

    const { scrapeTweets, scrapeFollowersList } = await import('../src/content/scraper');
    window.dispatchEvent(new CustomEvent('__xrep_graphql__', { detail: JSON.stringify(timelinePayload) }));
    window.dispatchEvent(new CustomEvent('__xrep_graphql__', { detail: JSON.stringify(followersPayload) }));

    document.body.innerHTML = `
      <article data-testid="tweet">
        <div data-testid="User-Name"><span>Api Builder</span></div>
        <a href="/ApiBuilder/status/999111">link</a>
        <div data-testid="tweetText">Shipping our new AI developer tool in public today!</div>
        <time datetime="${new Date(Date.now() - 10 * 60_000).toISOString()}"></time>
        <div data-testid="like">5</div>
        <div data-testid="reply">1</div>
      </article>
      <div data-testid="UserCell"><a href="/DomFollower">@DomFollower</a></div>
    `;

    const scanRes = await scrapeTweets(
      {
        minLikes: 0,
        maxAgeHours: 24,
        minFollowers: 0,
        maxFollowers: 50000,
        authorCooldownHours: 48,
        blockedWords: [],
        skipReplies: true,
      },
      [],
      [],
    );
    expect(scanRes.ok).toBe(true);
    if (scanRes.ok) {
      expect(scanRes.tweets[0].authorFollowers).toBe(4200);
    }

    const followerRes = await scrapeFollowersList(100);
    expect(followerRes.ok).toBe(true);
    if (followerRes.ok) {
      expect(followerRes.handles).toContain('ApiFollower');
      expect(followerRes.handles).toContain('DomFollower');
      expect(followerRes.complete).toBe(true);
    }
  });
});
