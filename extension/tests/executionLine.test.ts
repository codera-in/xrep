import { describe, expect, it } from 'vitest';
import { executionDetail, SHORT_REASON_CHARS, shortReason } from '../src/shared/executionLine';

const at1045 = new Date(2026, 11, 16, 10, 45).getTime();

describe('side panel result lines', () => {
  it('names a timeout plainly, with its time', () => {
    expect(executionDetail({ ok: false, message: 'Content script timed out on PUBLISH_POST', timestamp: at1045 })).toBe(
      '· timed out · 10:45',
    );
  });

  it('shows only the time for a success', () => {
    expect(executionDetail({ ok: true, message: 'Posted on X', timestamp: at1045 })).toBe('· 10:45');
  });

  it('cuts an unknown reason short, and says when none was sent', () => {
    const long = 'Something unusual happened on the page that nobody planned for at all';
    expect(shortReason(long).length).toBe(SHORT_REASON_CHARS);
    expect(shortReason(long).endsWith('…')).toBe(true);
    expect(executionDetail({ ok: false, message: '', timestamp: at1045 })).toBe('· no reason sent back · 10:45');
  });

  it('gives known failures short names', () => {
    expect(shortReason('Post button not found or disabled.')).toBe('post button missing');
    expect(shortReason('Reply composer did not open (post page)')).toBe('composer did not open');
  });
});
