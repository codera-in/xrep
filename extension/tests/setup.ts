// Tests must never reach the real network. The Mac app listens on 127.0.0.1:4789 while the
// owner uses it, and a test that saved settings through the real fetch overwrote their live
// settings with test defaults. Any test that needs fetch stubs it; anything else fails loudly.
globalThis.fetch = (async (url: string | URL | Request) => {
  throw new Error(`Real network is blocked in tests (tried ${String(url)}). Stub fetch first.`);
}) as typeof fetch;
