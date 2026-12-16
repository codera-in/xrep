import { afterEach, describe, expect, it, vi } from 'vitest';
import { explainTabError, publishTimeoutMs, showXRepWindowIfHidden } from '../src/background/orchestrator';

describe('explainTabError', () => {
  it("puts Chrome's closed-channel error into plain words", () => {
    const chromeErr = new Error(
      'A listener indicated an asynchronous response by returning true, but the message channel closed before a response was received',
    );
    expect(explainTabError(chromeErr, 'POST_REPLY').message).toBe(
      'The X page reloaded or moved away during POST_REPLY, so this step was skipped. XRep tries again on the next run.',
    );
    expect(explainTabError(new Error('Could not establish connection. Receiving end does not exist.'), 'SCAN_TWEETS').message).toContain(
      'reloaded or moved away',
    );
  });

  it('passes other errors through unchanged', () => {
    const other = new Error('Post button not found or disabled.');
    expect(explainTabError(other, 'POST_REPLY')).toBe(other);
  });
});

describe('publishTimeoutMs', () => {
  it('keeps 90 s for short posts and grows with long ones, which type slowly in a hidden window', () => {
    expect(publishTimeoutMs('short post')).toBe(90_000);
    // A 420-character post: about 210 bursts at 1 s each while hidden, so well over 90 s.
    expect(publishTimeoutMs('x'.repeat(420))).toBeGreaterThanOrEqual(240_000);
  });
});

const XREP_WINDOW = 7;
const OWNER_WINDOW = 3;

/** A fake Chrome whose XRep window turns visible once it is un-minimized or focused, as `showsWhen` says. */
function fakeChrome(opts: { hidden: boolean; state?: string; showsWhen?: 'restored' | 'focused' }) {
  let hidden = opts.hidden;
  const updates: Array<[number, Record<string, unknown>]> = [];
  (globalThis as unknown as { chrome: unknown }).chrome = {
    tabs: { sendMessage: async () => ({ visibility: hidden ? 'hidden' : 'visible' }) },
    windows: {
      get: async () => ({ id: XREP_WINDOW, state: opts.state ?? 'normal' }),
      getLastFocused: async () => ({ id: OWNER_WINDOW }),
      update: async (id: number, info: Record<string, unknown>) => {
        updates.push([id, info]);
        if (opts.showsWhen === 'restored' && info.state === 'normal') hidden = false;
        if (opts.showsWhen === 'focused' && info.focused === true) hidden = false;
        return {};
      },
    },
  };
  return updates;
}

describe('XRep window hidden during a page step', () => {
  afterEach(() => {
    vi.useRealTimers();
  });

  it('leaves windows alone when the page is already drawn', async () => {
    const updates = fakeChrome({ hidden: false });
    const giveBack = await showXRepWindowIfHidden(1, XREP_WINDOW);
    await giveBack();
    expect(updates).toEqual([]);
  });

  it('un-minimizes without taking focus when that is enough', async () => {
    vi.useFakeTimers();
    const updates = fakeChrome({ hidden: true, state: 'minimized', showsWhen: 'restored' });
    const pending = showXRepWindowIfHidden(1, XREP_WINDOW);
    await vi.runAllTimersAsync();
    await (await pending)();
    expect(updates).toEqual([[XREP_WINDOW, { state: 'normal', focused: false }]]);
  });

  it('brings a covered window forward for the step, then gives focus back to the owner', async () => {
    vi.useFakeTimers();
    const updates = fakeChrome({ hidden: true, showsWhen: 'focused' });
    const pending = showXRepWindowIfHidden(1, XREP_WINDOW);
    await vi.runAllTimersAsync();
    const giveBack = await pending;
    expect(updates).toEqual([[XREP_WINDOW, { focused: true }]]);
    await giveBack();
    expect(updates[1]).toEqual([OWNER_WINDOW, { focused: true }]);
  });
});
