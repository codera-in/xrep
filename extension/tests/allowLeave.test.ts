// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest';
import { allowLeave, resetAllowLeaveForTests } from '../src/content/allowLeave';
import { navigateAutomationTab } from '../src/background/orchestrator';
import { openOrUpdateTargetTab } from '../src/background/desktopBridge';

const XREP_TAB = 11;
const XREP_WINDOW = 7;
const OWNER_TAB = 22;
const OWNER_WINDOW = 3;

/** A fake Chrome with XRep's tab in XRep's window and the owner's X tab in theirs. Records calls in order. */
function fakeChrome(opts: { managedTab?: boolean } = {}) {
  const calls: string[] = [];
  const store: Record<string, unknown> = {
    xrep_stats: {
      date: new Date().toISOString().slice(0, 10),
      todayTarget: 20, repliesSent: 0, status: 'idle',
      ...(opts.managedTab === false ? {} : { managedTabId: XREP_TAB }),
      managedWindowId: XREP_WINDOW,
    },
  };
  const tabs: Record<number, { id: number; windowId: number; url: string; status: string }> = {
    [XREP_TAB]: { id: XREP_TAB, windowId: XREP_WINDOW, url: 'https://x.com/intent/post?text=hi', status: 'complete' },
    [OWNER_TAB]: { id: OWNER_TAB, windowId: OWNER_WINDOW, url: 'https://x.com/home', status: 'complete' },
  };
  vi.stubGlobal('chrome', {
    storage: {
      local: {
        get: async (keys: string | string[]) => {
          const list = typeof keys === 'string' ? [keys] : keys;
          return Object.fromEntries(list.filter((k) => k in store).map((k) => [k, store[k]]));
        },
        set: async (o: Record<string, unknown>) => Object.assign(store, o),
      },
    },
    tabs: {
      get: async (id: number) => {
        if (!tabs[id]) throw new Error('No tab');
        return tabs[id];
      },
      query: async () => Object.values(tabs),
      sendMessage: async (id: number, msg: { type: string }) => {
        calls.push(`message ${id} ${msg.type}`);
        return { ok: true };
      },
      update: async (id: number, props: { url?: string }) => {
        calls.push(`update ${id} ${props.url}`);
        return tabs[id];
      },
      create: async (props: { url: string; windowId?: number }) => {
        calls.push(`create ${props.windowId ?? 'owner'} ${props.url}`);
        tabs[99] = { id: 99, windowId: props.windowId ?? OWNER_WINDOW, url: props.url, status: 'complete' };
        return tabs[99];
      },
    },
    windows: { get: async (id: number) => ({ id }) },
  });
  return calls;
}

describe('No "Leave site?" dialog in XRep’s own tab', () => {
  afterEach(() => {
    vi.unstubAllGlobals();
    vi.useRealTimers();
    resetAllowLeaveForTests();
  });

  it('stops the page’s beforeunload handler once XRep allows leaving', () => {
    const page = vi.fn((e: Event) => e.preventDefault());
    window.addEventListener('beforeunload', page); // X's handler, registered first
    window.dispatchEvent(new Event('beforeunload', { cancelable: true }));
    expect(page).toHaveBeenCalledTimes(1); // before: X's warning runs

    allowLeave();
    window.dispatchEvent(new Event('beforeunload', { cancelable: true }));
    expect(page).toHaveBeenCalledTimes(1); // after: it does not
    window.removeEventListener('beforeunload', page);
  });

  it('tells XRep’s tab before moving it, and never touches the owner’s tab that way', async () => {
    const calls = fakeChrome();
    await navigateAutomationTab(XREP_TAB, 'https://x.com/a/status/1');
    expect(calls).toEqual([`message ${XREP_TAB} ALLOW_LEAVE`, `update ${XREP_TAB} https://x.com/a/status/1`]);

    calls.length = 0;
    await navigateAutomationTab(OWNER_TAB, 'https://x.com/b/status/2');
    expect(calls).toEqual([`update ${OWNER_TAB} https://x.com/b/status/2`]);
  });

  it('a Mac job uses XRep’s tab, or a new one in XRep’s window: never the owner’s open X tab', async () => {
    vi.useFakeTimers();
    let calls = fakeChrome();
    let pending = openOrUpdateTargetTab('https://x.com/compose/post');
    await vi.runAllTimersAsync();
    expect(await pending).toBe(XREP_TAB);
    expect(calls.some((c) => c.startsWith(`update ${OWNER_TAB}`))).toBe(false);

    calls = fakeChrome({ managedTab: false });
    pending = openOrUpdateTargetTab('https://x.com/compose/post');
    await vi.runAllTimersAsync();
    await pending;
    expect(calls).toEqual([`create ${XREP_WINDOW} https://x.com/compose/post`]);
  });
});
