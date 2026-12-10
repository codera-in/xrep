import type { ContentMessage } from '../shared/types';
import { followAuthorOnPage, followBackFromNotifications, postReply, publishStandalonePost } from './interactor';
import { publishLinkedInComment, publishLinkedInPost, scanLinkedInFeed } from './linkedin';
import { scrapeFollowerCount, scrapeFollowersList, scrapeMentions, scrapeTweets } from './scraper';

chrome.runtime.onMessage.addListener((message: ContentMessage, _sender, sendResponse) => {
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

    if (
      message.type === 'POST_REPLY' ||
      message.type === 'PUBLISH_POST' ||
      message.type === 'FOLLOW_BACK_FOLLOWERS' ||
      message.type === 'FOLLOW_ON_PAGE' ||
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
    }
  })().catch((err) => {
    sendResponse({
      ok: false,
      reason: 'error',
      message: err instanceof Error ? err.message : String(err),
    });
  });

  return true;
});
