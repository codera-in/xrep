/**
 * Passive MAIN-world fetch interceptor for X's internal GraphQL responses.
 * Reads cloned responses X's own UI already triggers (zero extra requests)
 * and forwards extracted user follower counts + follower-list handles to the
 * isolated content script via CustomEvent.
 */

export interface InterceptedGraphQLPayload {
  kind: 'timeline' | 'followers';
  users: Array<{ handle: string; followers: number }>;
  followerHandles: string[];
}

const MAX_WALK_NODES = 6000;

export function extractGraphQLPayload(url: string, json: unknown): InterceptedGraphQLPayload | null {
  if (!url.includes('/i/api/graphql/') || !json || typeof json !== 'object') return null;

  const isFollowersEndpoint =
    url.includes('/Followers') || url.includes('/BlueVerifiedFollowers');

  const usersMap = new Map<string, number>();
  const followerHandlesMap = new Map<string, string>();
  const stack: unknown[] = [json];
  let visited = 0;

  while (stack.length > 0 && visited < MAX_WALK_NODES) {
    const node = stack.pop();
    visited += 1;
    if (!node || typeof node !== 'object') continue;

    if (Array.isArray(node)) {
      for (let i = 0; i < node.length; i++) {
        stack.push(node[i]);
      }
      continue;
    }

    const obj = node as Record<string, unknown>;
    const legacy = obj.legacy as Record<string, unknown> | undefined;
    if (legacy && typeof legacy === 'object') {
      const screenName = legacy.screen_name;
      const followersCount = legacy.followers_count;
      if (typeof screenName === 'string' && screenName.length > 0) {
        const key = screenName.toLowerCase();
        if (typeof followersCount === 'number' && Number.isFinite(followersCount)) {
          usersMap.set(key, followersCount);
        }
        if (isFollowersEndpoint && !followerHandlesMap.has(key)) {
          followerHandlesMap.set(key, screenName);
        }
      }
    }

    for (const val of Object.values(obj)) {
      if (val && typeof val === 'object') {
        stack.push(val);
      }
    }
  }

  if (usersMap.size === 0 && followerHandlesMap.size === 0) return null;

  return {
    kind: isFollowersEndpoint ? 'followers' : 'timeline',
    users: Array.from(usersMap.entries()).map(([handle, followers]) => ({ handle, followers })),
    followerHandles: Array.from(followerHandlesMap.values()),
  };
}

function installFetchInterceptor(): void {
  if (typeof window === 'undefined' || typeof window.fetch !== 'function') return;
  const w = window as unknown as { __xrepFetchHooked?: boolean; fetch: typeof fetch };
  if (w.__xrepFetchHooked) return;
  w.__xrepFetchHooked = true;

  const origFetch = w.fetch.bind(window);
  w.fetch = async function (...args: Parameters<typeof fetch>): Promise<Response> {
    const res = await origFetch(...args);
    try {
      const req = args[0];
      const url = typeof req === 'string' ? req : req instanceof Request ? req.url : String(req);
      if (res.ok && url.includes('/i/api/graphql/')) {
        res
          .clone()
          .json()
          .then((data) => {
            const payload = extractGraphQLPayload(url, data);
            if (payload) {
              window.dispatchEvent(
                new CustomEvent('__xrep_graphql__', { detail: JSON.stringify(payload) }),
              );
            }
          })
          .catch(() => {});
      }
    } catch {
      // Never interfere with X's own fetch calls
    }
    return res;
  };
}

installFetchInterceptor();
