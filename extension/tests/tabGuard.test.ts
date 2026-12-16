import { describe, expect, it } from 'vitest';
import { isSupportedSiteUrl, isXUrl } from '../src/background/orchestrator';

describe('XRep only drives X and LinkedIn tabs', () => {
  it('reuses its tab only while that tab is on X', () => {
    expect(isXUrl('https://x.com/home')).toBe(true);
    expect(isXUrl('https://twitter.com/someone/status/1')).toBe(true);
    expect(isXUrl('https://github.com/x.com')).toBe(false);
    expect(isXUrl('https://news.ycombinator.com/')).toBe(false);
    expect(isXUrl(undefined)).toBe(false);
  });

  it('never sends page commands to another site', () => {
    expect(isSupportedSiteUrl('https://www.linkedin.com/feed/')).toBe(true);
    expect(isSupportedSiteUrl('https://x.com/intent/post?in_reply_to=1')).toBe(true);
    expect(isSupportedSiteUrl('https://mail.google.com/')).toBe(false);
    expect(isSupportedSiteUrl('chrome://extensions')).toBe(false);
    expect(isSupportedSiteUrl('https://x.com.evil.example/')).toBe(false);
  });
});
