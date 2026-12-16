// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest';
import {
  detectLinkedInIssue,
  publishLinkedInComment,
  publishLinkedInPost,
  scanLinkedInFeed,
} from '../src/content/linkedin';
import { ensureDesktopPollAlarm, pollDesktopBridge } from '../src/background/desktopBridge';

describe('LinkedIn adapter & desktop bridge poller', () => {
  it('detects LinkedIn login/checkpoint issues and handles missing DOM controls', async () => {
    document.body.innerHTML = '<div>Please verify your identity to continue</div>';
    const issue = detectLinkedInIssue();
    expect(issue?.reason).toBe('challenge');
    const blocked = await publishLinkedInPost('hi', true);
    expect(blocked.ok).toBe(false);

    document.body.innerHTML = '<div>Normal feed without buttons</div>';
    const noBtn = await publishLinkedInPost('hi', false);
    expect(noBtn.ok).toBe(false);
    if (!noBtn.ok) expect(noBtn.reason).toBe('not_found');

    const noComment = await publishLinkedInComment('hi', false);
    expect(noComment.ok).toBe(false);
  });

  it('publishes LinkedIn posts (dryRun & live) and comments in DOM, and scans organic feed', async () => {
    document.body.innerHTML = `
      <button>Start a post</button>
      <div class="share-creation-state__text-editor">
        <div class="ql-editor" contenteditable="true"></div>
      </div>
      <button class="share-actions__primary-action">Post</button>
      <div class="comments-comment-box__form">
        <div contenteditable="true"></div>
        <button class="comments-comment-box__submit-button">Comment</button>
      </div>
      <div class="feed-shared-update-v2" data-urn="urn:li:activity:12345">
        <div class="update-components-actor__name"><span aria-hidden="true">Sedhu</span></div>
        <div class="update-components-text">Building a native SwiftUI control plane for X and LinkedIn!</div>
      </div>
      <div class="feed-shared-update-v2" data-urn="urn:li:activity:99999">
        <span>Promoted</span>
        <div class="update-components-text">Buy this enterprise webinar ticket now!!</div>
      </div>
    `;

    const postDry = await publishLinkedInPost('Hello LinkedIn from XRepMac!', true);
    expect(postDry.ok).toBe(true);
    expect(document.querySelector('.ql-editor')?.textContent).toContain('Hello LinkedIn from XRepMac!');

    const postLive = await publishLinkedInPost('Live LinkedIn post!', false);
    expect(postLive.ok).toBe(true);

    const commentLive = await publishLinkedInComment('Great engineering breakdown!', false);
    expect(commentLive.ok).toBe(true);

    const scanRes = await scanLinkedInFeed();
    expect(scanRes.ok).toBe(true);
    if (scanRes.ok) {
      expect(scanRes.tweets.length).toBe(1);
      expect(scanRes.tweets[0].authorName).toBe('Sedhu');
    }
  });

  it('polls XRepMac /jobs/pending for X & LinkedIn jobs, syncs /config, and reports errors', async () => {
    const store: Record<string, unknown> = {};
    const alarms: Record<string, unknown> = {};
    (globalThis as Record<string, unknown>).chrome = {
      storage: {
        local: {
          get: async (k: string) => ({ [k]: store[k] }),
          set: async (items: Record<string, unknown>) => Object.assign(store, items),
        },
      },
      alarms: {
        get: async (n: string) => alarms[n],
        create: async (n: string, info: unknown) => {
          alarms[n] = info;
        },
      },
      tabs: {
        query: async () => [{ id: 12, status: 'complete' }],
        update: async () => ({ id: 12, status: 'complete' }),
        get: async () => ({ id: 12, status: 'complete', url: 'https://www.linkedin.com/feed/' }),
        sendMessage: async (_tabId: number, msg: { type: string }) => {
          if (msg.type === 'SCAN_TWEETS' || msg.type === 'LI_SCAN_FEED') {
            return { ok: true, tweets: [{ tweetId: '1', text: 'hi' }] };
          }
          if (msg.type === 'POST_REPLY') {
            return { ok: false, reason: 'not_found', message: 'Reply box missing' };
          }
          return { ok: true };
        },
      },
    };

    await ensureDesktopPollAlarm();
    expect(Object.keys(alarms).length).toBe(1);

    const mockFetch = vi
      .fn()
      .mockResolvedValueOnce({
        ok: true,
        json: async () => ({
          jobs: [
            {
              id: 'job-li-1',
              accountId: 'li-officekit',
              accountLabel: 'LinkedIn Page · OfficeKit',
              platform: 'linkedin',
              action: 'PUBLISH_POST',
              text: 'OfficeKit v2.1 shipped!',
              targetUrl: 'https://www.linkedin.com/company/officekit/admin/',
              dryRun: true,
            },
            {
              id: 'job-li-2',
              accountId: 'li-personal',
              accountLabel: 'LinkedIn · Personal',
              platform: 'linkedin',
              action: 'PUBLISH_REPLY',
              text: 'Nice post!',
              targetUrl: 'https://www.linkedin.com/feed/update/1/',
              dryRun: true,
            },
            {
              id: 'job-li-3',
              accountId: 'li-personal',
              accountLabel: 'LinkedIn · Personal',
              platform: 'linkedin',
              action: 'SCAN_FEED',
              text: '',
              dryRun: true,
            },
            {
              id: 'job-x-1',
              accountId: 'x-personal',
              accountLabel: 'X · @sedhu',
              platform: 'x',
              action: 'PUBLISH_POST',
              text: 'X post',
              dryRun: true,
            },
            {
              id: 'job-x-2',
              accountId: 'x-personal',
              accountLabel: 'X · @sedhu',
              platform: 'x',
              action: 'PUBLISH_REPLY',
              text: 'X reply',
              targetUrl: 'https://x.com/a/status/12345',
              dryRun: true,
            },
            {
              id: 'job-x-3',
              accountId: 'x-personal',
              accountLabel: 'X · @sedhu',
              platform: 'x',
              action: 'SCAN_FEED',
              text: '',
              dryRun: true,
            },
          ],
        }),
      })
      .mockResolvedValueOnce({
        ok: true,
        json: async () => ({
          ok: true,
          dryRun: true,
          discoverySource: 'both',
          minFollowers: 200,
          maxFollowers: 25000,
          maxPostAgeHours: 12,
          authorCooldownHours: 48,
        }),
      })
      .mockResolvedValue({ ok: true, json: async () => ({ ok: true }) });

    const status = await pollDesktopBridge(mockFetch as unknown as typeof fetch);
    expect(status.connected).toBe(true);
    expect(status.recentExecutions.length).toBe(5);

    const offlineFetch = vi.fn().mockRejectedValue(new Error('offline'));
    const offlineStatus = await pollDesktopBridge(offlineFetch as unknown as typeof fetch);
    expect(offlineStatus.connected).toBe(false);
  });
});
