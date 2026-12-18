// @vitest-environment jsdom
import { describe, expect, it, vi } from 'vitest';
import {
  collectVisibleBookmarks,
  syncBookmarksOnPage,
  extractLinkedInBookmarkFromElement,
  extractXBookmarkFromArticle,
  selectXBookmarksTab,
  clickLinkedInShowMore,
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

  it('finds LinkedIn saved posts by their post links when the page has no data-urn cards', () => {
    document.body.innerHTML = `
      <ul>
        <li><div class="x1"><a href="https://www.linkedin.com/in/elena/">Elena Verna</a>
          <p>Reverse trials beat hard paywalls.</p>
          <a href="https://www.linkedin.com/feed/update/urn:li:activity:111/">open</a>
          <a href="https://www.linkedin.com/feed/update/urn:li:activity:111/">see more</a></div></li>
        <li><div data-chameleon-result-urn="urn:li:activity:222"><p>Ship small, ship often.</p>
          <a href="https://www.linkedin.com/feed/update/urn:li:activity:222/">open</a></div></li>
      </ul>`;
    const items = collectVisibleBookmarks('linkedin');
    expect(items.map((i) => i.postId)).toEqual(['urn:li:activity:111', 'urn:li:activity:222']);
    expect(items[0].rawText).toContain('Reverse trials');
  });

  it('waits for X posts that render after the page loads', async () => {
    document.body.innerHTML = '';
    setTimeout(() => {
      document.body.innerHTML = `<article data-testid="tweet">
        <div data-testid="User-Name">Ana @ana</div>
        <a href="/ana/status/42"><time datetime="2026-12-18T05:00:00Z">1h</time></a>
        <div data-testid="tweetText">Late post</div></article>`;
    }, 700);
    window.scrollBy = vi.fn() as unknown as typeof window.scrollBy;
    const res = await syncBookmarksOnPage('x', [], 1, 3000);
    expect(res.ok && res.items.map((i) => i.postId)).toEqual(['42']);
  });

  it('says what the page held when no posts ever appear', async () => {
    document.body.innerHTML = '<article><div>Ad, no text</div></article>';
    const res = await syncBookmarksOnPage('x', [], 60, 600);
    expect(res.ok).toBe(true);
    expect(res.ok && res.items).toEqual([]);
    expect(res.ok && res.note).toMatch(/no readable posts .*\(1 post blocks seen, 0 with a post link, 0 with text\)/);
  });

  it("selects the Bookmarks tab on X's History page", () => {
    document.body.innerHTML =
      '<div role="tab" aria-selected="false" id="bm">Bookmarks</div><div role="tab" aria-selected="true">Likes</div>';
    const clicks: string[] = [];
    document.getElementById('bm')!.addEventListener('click', () => clicks.push('bm'));
    expect(selectXBookmarksTab()).toBe(true);
    expect(clicks).toEqual(['bm']);
    document.getElementById('bm')!.setAttribute('aria-selected', 'true');
    expect(selectXBookmarksTab()).toBe(false);
  });

  it('reads an X post without tweetText, using its timestamp link and language-tagged text', () => {
    document.body.innerHTML = `<article>
      <a href="/jake/status/111/photo/1">photo</a>
      <div data-testid="User-Name">Jake @jake</div>
      <a href="/jake/status/222"><time datetime="2026-12-17T10:00:00.000Z">21h</time></a>
      <div lang="en">step by step breakdown of how I'd take an app to $10k MRR</div>
    </article>`;
    const item = extractXBookmarkFromArticle(document.querySelector('article')!);
    expect(item?.postId).toBe('222');
    expect(item?.postUrl).toBe('https://x.com/jake/status/222');
    expect(item?.rawText).toMatch(/^step by step/);
  });

  it('keeps reading past posts it already has, so older saves are found', async () => {
    document.body.innerHTML = ['1', '2', '3']
      .map((id) => `<article><a href="/a/status/${id}"><time>t</time></a><div data-testid="tweetText">post ${id}</div></article>`)
      .join('');
    const res = await syncBookmarksOnPage('x', ['1', '2'], 60, 600);
    expect(res.ok && res.items.map((i) => i.postId)).toEqual(['3']);
  });

  it("clicks LinkedIn's Show more results button", () => {
    document.body.innerHTML = '<button id="m">Show more results</button>';
    let clicked = false;
    document.getElementById('m')!.addEventListener('click', () => (clicked = true));
    expect(clickLinkedInShowMore()).toBe(true);
    expect(clicked).toBe(true);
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
