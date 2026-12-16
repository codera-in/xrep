/**
 * Replies were spotted as AI (Dec 16 2026: "stop generating responses with AI", and the account landed
 * in "show probably spam") because every one had the same shape: praise, "curious if…?", emojis.
 * Used by auto-replies, mention replies and Reply Draft.
 */
export const NATURAL_STYLE_RULE =
  'Sound like a real person typing fast, not a template. Do NOT open by praising the post ("love this", "such a clever", "this is huge", "great point"). Do NOT use the "curious if / curious how / have you seen real traction" question pattern, and do not tack a generic question onto a statement. Say one specific thing instead: a concrete detail from the user\'s own work, a short honest take, or one precise question about a detail in the post. Vary the shape: often a plain statement with no question. Usually no emoji; at most one, only when it truly fits.';
