// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import {
  countFromLabel,
  describeTextBoxes,
  engagementButton,
  findComposerBox,
  findNewPostBox,
  findSendButton,
  isFollowButtonFor,
  postTextElement,
  replyThreadState,
  textWithoutComposer,
  timestampFromPostId,
} from '../src/content/xDom';
import { postContextFor } from '../src/content/replyDrafter';

// Shape of x.com's Dec 2026 layout, taken from the live page: no data-testid anywhere.
const NEW_POST_PAGE = `
  <main>
    <article class="flex flex-col gap-1">
      <a href="/Sarakhan49309">Dr_SaRa</a>
      <a href="/Sarakhan49309/status/2131706086713426352">4:31 PM</a>
      <a href="/Sarakhan49309/status/2131706086713426352/analytics">448 Views</a>
      <div lang="en">Founders, show me what you're building. Drop your startup URL below!</div>
      <button data-engagement-action="reply" aria-label="6 Replies. Reply"></button>
      <button data-engagement-action="like" aria-label="1.2K Likes. Like"></button>
      <div data-composer="v1">
        <span>Replying to @Sarakhan49309</span>
        <textarea placeholder="Post your reply" aria-label="Post your reply"></textarea>
        <button type="button">Reply</button>
      </div>
    </article>
  </main>`;

describe('follow and new-post targets', () => {
  it("follows only the author's button, never a Who-to-follow suggestion", () => {
    document.body.innerHTML = `
      <aside><h2>Relevant people</h2>
        <div><a href="/sandip_dev_07">sandip.ts</a><button>Follow</button></div></aside>
      <aside><h2>Who to follow</h2>
        <div><a href="/maia_glitch">Maia</a><button>Follow</button></div>
        <div><a href="/kodexnode">bryan</a><button>Follow</button></div></aside>`;
    const [author, maia] = Array.from(document.querySelectorAll('button'));
    expect(isFollowButtonFor(author, 'sandip_dev_07')).toBe(true);
    expect(isFollowButtonFor(maia, 'sandip_dev_07')).toBe(false);
  });

  it('finds the compose box, not a reply box', () => {
    document.body.innerHTML = `
      <div role="dialog"><textarea placeholder="What's happening?"></textarea><button>Post</button></div>`;
    expect(findNewPostBox(document)?.getAttribute('placeholder')).toBe("What's happening?");
  });
});

describe('already replied, waiting for the author', () => {
  const thread = (extra: string): string => `
    <article><a href="/624CEO/status/2000000000000000100">post</a><div lang="en">Batching content on Saturdays.</div></article>
    <article><a href="/imsedhu/status/2000000000000000200">8m</a><div lang="en">blocking saturday afternoons sounds like the move</div></article>
    ${extra}`;

  it('sees my reply under the post, with no answer yet', () => {
    document.body.innerHTML = thread('');
    expect(replyThreadState(document, '2000000000000000100', '624CEO', 'imsedhu')).toEqual({
      mineOnPage: true,
      authorAnsweredAfterMine: false,
    });
  });

  it('sees the author answer after my reply, so drafting is allowed again', () => {
    document.body.innerHTML = thread(
      '<article><a href="/624CEO/status/2000000000000000300">2m</a><div lang="en">Yes, it keeps me sane!</div></article>',
    );
    expect(replyThreadState(document, '2000000000000000100', '@624CEO', 'IMSEDHU').authorAnsweredAfterMine).toBe(true);
  });

  it('finds nothing without my handle or when I have not replied', () => {
    document.body.innerHTML = thread('');
    expect(replyThreadState(document, '2000000000000000100', '624CEO', '').mineOnPage).toBe(false);
    expect(replyThreadState(document, '2000000000000000100', '624CEO', 'someoneelse').mineOnPage).toBe(false);
  });
});

describe("X's new layout", () => {
  it('reads the post text from the [lang] block, never the reply box', () => {
    document.body.innerHTML = NEW_POST_PAGE;
    const article = document.querySelector('article') as Element;
    expect(postTextElement(article)?.textContent).toContain('show me what you');
  });

  it('works out the post time from the post id', () => {
    const iso = timestampFromPostId('2131706086713426352');
    expect(iso.startsWith('2026-12-12')).toBe(true);
    expect(timestampFromPostId('not-an-id')).toBe('');
  });

  it('reads counts from the engagement labels', () => {
    document.body.innerHTML = NEW_POST_PAGE;
    const article = document.querySelector('article') as Element;
    expect(countFromLabel(engagementButton(article, 'reply')?.getAttribute('aria-label'))).toBe(6);
    expect(countFromLabel(engagementButton(article, 'like')?.getAttribute('aria-label'))).toBe(1200);
  });

  it('does not treat a post as a reply because of its own reply box', () => {
    document.body.innerHTML = NEW_POST_PAGE;
    const article = document.querySelector('article') as Element;
    expect(textWithoutComposer(article)).not.toContain('Replying to');
  });

  it('finds the reply textarea, and its Reply button only once text is in', () => {
    document.body.innerHTML = NEW_POST_PAGE;
    const box = findComposerBox(document) as HTMLTextAreaElement;
    expect(box.getAttribute('placeholder')).toBe('Post your reply');
    const send = document.querySelector('[data-composer] button') as HTMLButtonElement;
    send.disabled = true;
    expect(findSendButton(box)).toBeNull();
    send.disabled = false;
    expect(findSendButton(box)).toBe(send);
  });

  it("on a post's page, takes the composer's textarea even without a reply label, never the new-post box", () => {
    window.history.pushState({}, '', '/someone/status/2131706086713426352');
    try {
      document.body.innerHTML = `
        <div data-composer="v1"><textarea placeholder="What's happening?"></textarea></div>
        <article><div lang="en">A post</div>
          <div data-composer="v1"><textarea></textarea><button>Reply</button></div></article>`;
      const box = findComposerBox(document) as HTMLTextAreaElement;
      expect(box).not.toBeNull();
      expect(box.getAttribute('placeholder')).toBeNull();
      expect(describeTextBoxes(document)).toContain('in composer');
    } finally {
      window.history.pushState({}, '', '/');
    }
  });

  it('gives the drafter the post on a post page', () => {
    window.history.pushState({}, '', '/Sarakhan49309/status/2131706086713426352');
    try {
      document.body.innerHTML = NEW_POST_PAGE;
      const ctx = postContextFor(findComposerBox(document) as HTMLElement, 'x');
      expect(ctx.postText).toContain('Drop your startup URL');
      expect(ctx.postUrl).toBe('https://x.com/Sarakhan49309/status/2131706086713426352'.replace('https://x.com', window.location.origin));
    } finally {
      window.history.pushState({}, '', '/');
    }
  });

  it('reads the popup post above "Replying to", never a timeline post behind the popup', () => {
    document.body.innerHTML = `
      <main><article><div lang="en">thinking in two currencies is brutal, naira conversion</div></article></main>
      <div role="dialog">
Drafts
Chandan
@Chandan_blaster · 1h
I'm looking for cool products to try today
Promote your URL website /apps
Replying to @Chandan_blaster
        <div data-composer="v1"><textarea placeholder="Post your reply"></textarea><button>Reply</button></div>
      </div>`;
    const ctx = postContextFor(findComposerBox(document) as HTMLElement, 'x');
    expect(ctx.postText).toBe("I'm looking for cool products to try today\nPromote your URL website /apps");
    expect(ctx.authorName).toBe('@Chandan_blaster');
    expect(ctx.postText).not.toContain('naira');
  });

  it('skips a time on its own line after the handle', () => {
    document.body.innerHTML = `
      <div role="dialog">
Martin
@martin_valchev_
·
22h
What are you building right now?
Replying to @martin_valchev_
        <div data-composer="v1"><textarea placeholder="Post your reply"></textarea></div>
      </div>`;
    const ctx = postContextFor(findComposerBox(document) as HTMLElement, 'x');
    expect(ctx.postText).toBe('What are you building right now?');
  });

  it('gives the drafter the post in the reply popup, which has no article', () => {
    document.body.innerHTML = `
      <main><article><div lang="en">Some other timeline post</div></article></main>
      <div role="dialog">
        <div>
          <a href="/martin_valchev_">Martin</a>
          <div lang="en">Promote ur website or app URL. What are you building right now?</div>
          <span>Replying to @martin_valchev_</span>
        </div>
        <div data-composer="v1"><textarea placeholder="Post your reply"></textarea><button>Reply</button></div>
      </div>`;
    const ctx = postContextFor(findComposerBox(document) as HTMLElement, 'x');
    expect(ctx.postText).toContain('What are you building right now?');
  });
});
