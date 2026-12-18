import type { ContentMessage } from '../shared/types';
import {
  followAuthorOnPage,
  followBackFromNotifications,
  postReply,
  postReplyFromComposePage,
  publishStandalonePost,
} from './interactor';
import { publishLinkedInComment, publishLinkedInPost, scanLinkedInFeed } from './linkedin';
import { scrapeFollowerCount, scrapeFollowersList, scrapeMentions, scrapeTweets } from './scraper';
import { detectPlatform, setAutomationBusy, startReplyDrafter } from './replyDrafter';
import { allowLeave } from './allowLeave';
import { startBookmarkWatcher, syncBookmarksOnPage } from './bookmarks';

// A page script left over from a copy of XRep that was since reloaded or updated has no
// chrome.runtime. It does nothing then; reloading the tab brings in the current copy.
const extensionAlive = Boolean(globalThis.chrome?.runtime?.id);

// Reply drafter: shows the XRep mark on open reply and comment boxes. It only types; the owner sends.
const drafterPlatform = detectPlatform(window.location.hostname);
if (drafterPlatform && extensionAlive) {
  startReplyDrafter(drafterPlatform);
  startBookmarkWatcher(drafterPlatform);
}

if (extensionAlive) chrome.runtime.onMessage.addListener((message: ContentMessage, _sender, sendResponse) => {
  if (message.type === 'PAGE_VISIBILITY') {
    sendResponse({ visibility: document.visibilityState });
    return false;
  }
  if (message.type === 'ALLOW_LEAVE') {
    allowLeave();
    sendResponse({ ok: true });
    return false;
  }
  // Every message here comes from automation; keep the drafter out of the box meanwhile.
  setAutomationBusy(true);
  (async () => {
    if (message.type === 'SCAN_TWEETS') {
      const result = await scrapeTweets(
        message.filters,
        message.excludeTweetIds,
        message.cooldownHandles,
      );
      sendResponse(result);
      return;
    }

    if (message.type === 'SCAN_MENTIONS') {
      const result = await scrapeMentions(message.excludeTweetIds, message.maxAgeHours);
      sendResponse(result);
      return;
    }

    if (message.type === 'SYNC_BOOKMARKS') {
      const result = await syncBookmarksOnPage(message.platform, message.knownIds, message.maxItems);
      sendResponse(result);
      return;
    }

    // X replies are allowed: the owner chose Auto-Post for X (Dec 13 2026). The background decides
    // dry run vs live from the operating mode and enforces caps, cooldowns and the Mac app's pause.
    if (message.type === 'POST_REPLY') {
      if (detectPlatform(window.location.hostname) !== 'x') {
        sendResponse({ ok: false, reason: 'error', message: 'Replies are posted on X only for now.' });
        return;
      }
      const result = await postReply(message.tweetId, message.replyText, message.typingSpeed, message.dryRun);
      sendResponse(result);
      return;
    }
    if (message.type === 'POST_REPLY_COMPOSE_PAGE') {
      if (detectPlatform(window.location.hostname) !== 'x') {
        sendResponse({ ok: false, reason: 'error', message: 'Replies are posted on X only for now.' });
        return;
      }
      sendResponse(await postReplyFromComposePage(message.replyText, message.dryRun));
      return;
    }

    // Posts and follows on X: the owner turned on Daily Check-In, Product Posts, Handshake and
    // Follow-Back (Dec 14 2026). Mode, caps and the Mac app's pause are enforced in the background.
    if (
      message.type === 'PUBLISH_POST' ||
      message.type === 'FOLLOW_ON_PAGE' ||
      message.type === 'FOLLOW_BACK_FOLLOWERS'
    ) {
      if (detectPlatform(window.location.hostname) !== 'x') {
        sendResponse({ ok: false, reason: 'error', message: 'Posts and follows run on X only for now.' });
        return;
      }
      const result =
        message.type === 'PUBLISH_POST'
          ? await publishStandalonePost(message.postText, message.typingSpeed, message.dryRun)
          : message.type === 'FOLLOW_ON_PAGE'
            ? await followAuthorOnPage(message.handle, message.dryRun)
            : await followBackFromNotifications(message.maxCount, message.dryRun);
      sendResponse(result);
      return;
    }

    // Still locked (Safe Copilot): follower scraping and all LinkedIn writes.
    if (
      message.type === 'SCAN_FOLLOWERS' ||
      message.type === 'GET_FOLLOWER_COUNT' ||
      message.type === 'LI_PUBLISH_POST' ||
      message.type === 'LI_PUBLISH_COMMENT'
    ) {
      sendResponse({
        ok: false,
        reason: 'error',
        message: 'Safe Copilot Mode: automated DOM writes and follower scraping are disabled.',
      });
      return;
    }

    if (message.type === 'LI_SCAN_FEED') {
      const result = await scanLinkedInFeed();
      sendResponse(result);
      return;
    }

    // Always answer: an unanswered request surfaces in the side panel as Chrome's
    // "message channel closed before a response was received".
    sendResponse({ ok: false, reason: 'error', message: `This page does not handle ${String((message as { type?: unknown }).type)}.` });
  })()
    .catch((err) => {
      sendResponse({
        ok: false,
        reason: 'error',
        message: err instanceof Error ? err.message : String(err),
      });
    })
    .finally(() => setAutomationBusy(false));

  return true;
});
