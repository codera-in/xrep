// Sends extension and DOM log lines to the Mac app's log file through POST /telemetry.
// Content scripts cannot call the bridge (the page's origin is refused), so they send to the
// background worker, which calls this. The Mac app keeps the lines only in debug mode for level DEBUG.

import { getConfig } from '../shared/storage';
import { bridgeUrlFor } from '../shared/bridge';

const MAX_MESSAGE_CHARS = 400;

export async function sendDebugLog(
  level: 'ERROR' | 'WARN' | 'INFO' | 'DEBUG',
  source: string,
  message: string,
  fetchFn: typeof fetch = fetch,
): Promise<void> {
  try {
    const config = await getConfig();
    await fetchFn(`${bridgeUrlFor(config)}/telemetry`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ level, source, message: message.slice(0, MAX_MESSAGE_CHARS) }),
    });
  } catch {
    // Logging must never break the feature that is logging. A missing Mac app is silent.
  }
}
