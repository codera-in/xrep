// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest';
import {
  extractLinkedInBookmarkFromElement,
  extractXBookmarkFromArticle,
} from '../src/content/bookmarks';
import { fetchKnownBookmarkIds, ingestBookmarksToMac } from '../src/background/desktopBridge';

describe('Bookmark collector extension', () => {
  it('extracts X bookmark metadata, handle, and external links from tweet article DOM', () => {
    document.body.innerHTML = `
      <article data-testid="tweet">
        <div data-testid="User-Name">Simon Willison @simonw</div>
        <a href="/simonw/status/189401"><time datetime="2026-12-18T05:00:00Z">2h</time></a>
        <div data-testid="tweetText">SQLite FTS5 is great for local search.</div>
        <a href="https://github.com/asg017/sqlite-vec">github.com/asg017/sqlite-vec</a>
      </article>
    `;
    const article = document.querySelector('article')!;
    const item = extractXBookmarkFromArticle(article);
    expect(item).not.toBeNull();
    expect(item?.platform).toBe('x');
    expect(item?.postId).toBe('189401');
    expect(item?.authorHandle).toBe('@simonw');
    expect(item?.authorName).toBe('Simon Willison');
    expect(item?.rawText).toContain('SQLite FTS5');
    expect(item?.externalLinks).toEqual(['https://github.com/asg017/sqlite-vec']);
    expect(item?.savedAt).toBe('2026-12-18T05:00:00Z');
  });

  it('extracts LinkedIn saved post metadata from card DOM', () => {
    document.body.innerHTML = `
      <div data-urn="urn:li:activity:99210">
        <span class="update-components-actor__name">Elena Verna</span>
        <span class="update-components-actor__description">VP Growth</span>
        <div class="update-components-text">Reverse trials beat hard paywalls for dev tools.</div>
        <a href="https://www.linkedin.com/feed/update/urn:li:activity:99210/">Post</a>
      </div>
    `;
    const card = document.querySelector('[data-urn]')!;
    const item = extractLinkedInBookmarkFromElement(card);
    expect(item).not.toBeNull();
    expect(item?.platform).toBe('linkedin');
    expect(item?.postId).toBe('urn:li:activity:99210');
    expect(item?.authorName).toBe('Elena Verna');
    expect(item?.authorHandle).toBe('VP Growth');
    expect(item?.rawText).toContain('Reverse trials');
  });

  it('sends captured bookmarks to Mac bridge and fetches known IDs', async () => {
    const mockFetch = vi.fn(async (url: RequestInfo | URL) => {
      const s = String(url);
      if (s.includes('/bookmarks/ingest')) {
        return new Response(JSON.stringify({ ok: true, added: 1, total: 5 }), { status: 200 });
      }
      return new Response(JSON.stringify({ ok: true, knownIds: ['189401'] }), { status: 200 });
    }) as unknown as typeof fetch;

    const ingest = await ingestBookmarksToMac(
      [
        {
          platform: 'x',
          postId: '189401',
          postUrl: 'https://x.com/simonw/status/189401',
          authorName: 'Simon Willison',
          authorHandle: '@simonw',
          rawText: 'Local search',
        },
      ],
      mockFetch,
    );
    expect(ingest).toEqual({ ok: true, added: 1, total: 5 });

    const known = await fetchKnownBookmarkIds('x', mockFetch);
    expect(known).toEqual(['189401']);
  });
});
