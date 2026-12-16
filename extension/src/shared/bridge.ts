import type { ExtensionConfig } from './types';

export const DEFAULT_BRIDGE_URL = 'http://127.0.0.1:4789';

/** The Mac app's local bridge. Claude and Jev calls, settings and drafts all go through it. */
export function bridgeUrlFor(config: Pick<ExtensionConfig, 'productPosts'>): string {
  return config.productPosts?.bridgeUrl?.trim() || DEFAULT_BRIDGE_URL;
}
