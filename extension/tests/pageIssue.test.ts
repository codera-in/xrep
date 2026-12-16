// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { detectPageIssue, pageTextOutsidePosts } from '../src/content/scraper';

describe('safety pause only on X interface text, not on posts', () => {
  it('ignores a post that talks about rate limits or identity checks', () => {
    document.body.innerHTML = `
      <main>
        <article><div lang="en">Our API kept returning "rate limit exceeded" today. Also: verify your identity flows are painful.</div></article>
        <aside>Something went wrong. Try reloading.</aside>
      </main>`;
    expect(detectPageIssue()).toBeNull();
    expect(pageTextOutsidePosts()).not.toContain('rate limit');
  });

  it('pauses on X’s own rate-limit message', () => {
    document.body.innerHTML = '<main><div role="alert">Rate limit exceeded</div></main>';
    expect(detectPageIssue()?.reason).toBe('rate_limited');
  });

  it('pauses on "something went wrong" only when the timeline shows no posts', () => {
    document.body.innerHTML = '<main><div>Something went wrong. Try reloading.</div></main>';
    expect(detectPageIssue()?.reason).toBe('rate_limited');
  });

  it('pauses on an identity challenge outside posts', () => {
    document.body.innerHTML = '<div role="dialog">Verify your identity to continue</div>';
    expect(detectPageIssue()?.reason).toBe('challenge');
  });
});
