// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import {
  boxText,
  draftBlockReason,
  findReplyBox,
  postContextFor,
  typeIntoBox,
  detectPlatform,
  prefsFromStorage,
} from '../src/content/replyDrafter';

describe('drafting is manual by default', () => {
  it('waits for a click unless the viewer ticked Auto-draft', () => {
    expect(prefsFromStorage(undefined).autoDraftOnOpen).toBe(false);
    // The old switch defaulted to on; a saved old value no longer turns drafting on.
    expect(prefsFromStorage({ autoDraftOnOpen: true } as never).autoDraftOnOpen).toBe(false);
    expect(prefsFromStorage({ autoDraftV2: true }).autoDraftOnOpen).toBe(true);
    expect(prefsFromStorage({ profileByPost: { a: 'li-1' } }).profileByPost).toEqual({ a: 'li-1' });
  });
});

describe('when the drafter holds back', () => {
  const base = { ownHandle: 'imsedhu', alreadyReplied: false, mineOnPage: false, authorAnsweredAfterMine: false };

  it('does not draft a reply to your own post, such as your own earlier reply', () => {
    expect(draftBlockReason({ ...base, postAuthor: 'imsedhu' })).toContain('your own post');
    expect(draftBlockReason({ ...base, postAuthor: '@ImSedhu' })).toContain('your own post');
  });

  it("waits for the author after you replied, and drafts once they answer", () => {
    expect(draftBlockReason({ ...base, postAuthor: 'StickWithNate', alreadyReplied: true })).toContain('@stickwithnate');
    expect(
      draftBlockReason({ ...base, postAuthor: 'StickWithNate', alreadyReplied: true, authorAnsweredAfterMine: true }),
    ).toBeNull();
    expect(draftBlockReason({ ...base, postAuthor: 'StickWithNate' })).toBeNull();
  });
});

describe('finding the reply box', () => {
  it('finds the X reply box in a reply dialog', () => {
    document.body.innerHTML = `
      <div role="dialog">
        <article data-testid="tweet"><div data-testid="tweetText">Shipped our billing rewrite.</div></article>
        <div data-testid="tweetTextarea_0"><div contenteditable="true" role="textbox"></div></div>
      </div>`;
    const box = findReplyBox(document, 'x');
    expect(box).not.toBeNull();
    expect(box?.getAttribute('contenteditable')).toBe('true');
  });

  it('finds the LinkedIn comment box', () => {
    document.body.innerHTML = `
      <div class="comments-comment-box__form"><div class="ql-editor" contenteditable="true"></div></div>`;
    expect(findReplyBox(document, 'linkedin')).not.toBeNull();
  });

  it("finds the inline reply box on a post's own page, and ignores the home composer", () => {
    const composer = `
      <article data-testid="tweet"><div data-testid="tweetText">If you're in tech and AI, let's connect.</div></article>
      <div data-testid="tweetTextarea_0"><div contenteditable="true" role="textbox"></div></div>`;
    try {
      window.history.pushState({}, '', '/home');
      document.body.innerHTML = composer;
      expect(findReplyBox(document, 'x')).toBeNull();

      window.history.pushState({}, '', '/shakhzod1001/status/1234567890');
      document.body.innerHTML = composer;
      expect(findReplyBox(document, 'x')).not.toBeNull();
    } finally {
      window.history.pushState({}, '', '/');
    }
  });

  it("finds X's newer textarea reply box, types into it, and reads its text", () => {
    window.history.pushState({}, '', '/home');
    try {
      document.body.innerHTML = `
        <div><textarea placeholder="What's happening?"></textarea></div>
        <div><textarea placeholder="Post your reply"></textarea></div>`;
      const box = findReplyBox(document, 'x') as HTMLTextAreaElement;
      expect(box).not.toBeNull();
      expect(box.getAttribute('placeholder')).toBe('Post your reply');

      let inputs = 0;
      box.addEventListener('input', () => { inputs += 1; });
      expect(typeIntoBox(box, 'Shipping the billing rewrite this weekend.')).toBe(true);
      expect(box.value).toBe('Shipping the billing rewrite this weekend.');
      expect(boxText(box)).toBe('Shipping the billing rewrite this weekend.');
      expect(inputs).toBe(1);
    } finally {
      window.history.pushState({}, '', '/');
    }
  });

  it('returns null when no reply box is open', () => {
    document.body.innerHTML = '<main><p>timeline</p></main>';
    expect(findReplyBox(document, 'x')).toBeNull();
    expect(findReplyBox(document, 'linkedin')).toBeNull();
  });
});

describe('post context', () => {
  it('reads the X post text, author and link from the dialog', () => {
    document.body.innerHTML = `
      <div role="dialog">
        <article data-testid="tweet">
          <div data-testid="User-Name">Priya Nair @priya_builds</div>
          <div data-testid="tweetText">Shipped our billing rewrite today.</div>
          <a href="/priya_builds/status/123">time</a>
        </article>
        <div data-testid="tweetTextarea_0"><div contenteditable="true"></div></div>
      </div>`;
    const box = findReplyBox(document, 'x') as HTMLElement;
    const ctx = postContextFor(box, 'x');
    expect(ctx.postText).toBe('Shipped our billing rewrite today.');
    expect(ctx.authorName).toContain('Priya Nair');
    expect(ctx.postUrl).toContain('/status/123');
  });

  it('reads the LinkedIn post text and author from the feed card that holds the comment box', () => {
    document.body.innerHTML = `
      <div class="feed-shared-update-v2">
        <span class="update-components-actor__name">Marco Ruiz</span>
        <div class="update-components-text">Our pipeline grew 40% after we stopped chasing every lead.</div>
        <div class="comments-comment-box__form"><div class="ql-editor" contenteditable="true"></div></div>
      </div>`;
    const box = findReplyBox(document, 'linkedin') as HTMLElement;
    const ctx = postContextFor(box, 'linkedin');
    expect(ctx.postText).toContain('pipeline grew 40%');
    expect(ctx.authorName).toBe('Marco Ruiz');
  });
});

describe('typing into the box', () => {
  it('replaces the existing text with the draft and reports success', () => {
    document.body.innerHTML = '<div role="dialog"><div data-testid="tweetTextarea_0"><div contenteditable="true">old text</div></div></div>';
    const box = findReplyBox(document, 'x') as HTMLElement;
    expect(typeIntoBox(box, 'Congrats on shipping.')).toBe(true);
    expect(box.textContent).toBe('Congrats on shipping.');
  });
});

describe('platform detection', () => {
  it('maps the host to a platform', () => {
    expect(detectPlatform('x.com')).toBe('x');
    expect(detectPlatform('twitter.com')).toBe('x');
    expect(detectPlatform('www.linkedin.com')).toBe('linkedin');
    expect(detectPlatform('example.com')).toBeNull();
  });
});

describe('the drafter never sends', () => {
  it('has no click on a send or post button and no call to click()', () => {
    const src = readFileSync(join(__dirname, '..', 'src', 'content', 'replyDrafter.ts'), 'utf8');
    expect(src).not.toMatch(/\.click\(/);
    expect(src).not.toContain('tweetButton');
    expect(src).not.toContain('submit-button');
    expect(src).not.toMatch(/requestSubmit|\.submit\(/);
  });
});
