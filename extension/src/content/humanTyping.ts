import type { TypingSpeedRange } from '../shared/types';
import { composerText as editorText, setTextareaValue } from './xDom';

/** One burst of keys and the pause before the next burst. */
export interface TypingStep {
  /** All the text typed so far, after this burst. */
  typed: string;
  delayMs: number;
}

/** A person types a few keys at a time: 1 to this many characters per burst. */
const MAX_BURST_CHARS = 3;
/** Pause after , . ! ? : ; and line breaks, on top of the key time. */
const PUNCTUATION_PAUSE_MS: [number, number] = [180, 550];
/** Now and then a person stops between words to think. */
const THINKING_PAUSE_CHANCE = 0.06;
const THINKING_PAUSE_MS: [number, number] = [600, 1500];

function between(rand: () => number, [min, max]: [number, number]): number {
  return Math.round(min + rand() * Math.max(0, max - min));
}

/** Splits `text` into bursts with human pauses. A speed of 0 gives one burst with no pause. */
export function typingPlan(text: string, speed: TypingSpeedRange, rand: () => number = Math.random): TypingStep[] {
  if (!text || speed.maxMs <= 0) return text ? [{ typed: text, delayMs: 0 }] : [];
  const steps: TypingStep[] = [];
  let at = 0;
  while (at < text.length) {
    const size = 1 + Math.floor(rand() * MAX_BURST_CHARS);
    const end = Math.min(text.length, at + size);
    const burst = text.slice(at, end);
    let delayMs = 0;
    for (let i = 0; i < burst.length; i++) delayMs += between(rand, [speed.minMs, speed.maxMs]);
    const last = burst[burst.length - 1];
    if (/[,.!?:;\n]/.test(last)) delayMs += between(rand, PUNCTUATION_PAUSE_MS);
    else if (last === ' ' && rand() < THINKING_PAUSE_CHANCE) delayMs += between(rand, THINKING_PAUSE_MS);
    steps.push({ typed: text.slice(0, end), delayMs });
    at = end;
  }
  return steps;
}

/** How a burst goes into a rich-text box: X's Draft.js takes a paste once; others take insertText. */
export type RichInsert = 'paste' | 'insertText';

function selectAllOrEnd(box: HTMLElement, selectAll: boolean): void {
  const doc = box.ownerDocument;
  const range = doc.createRange();
  range.selectNodeContents(box);
  if (!selectAll) range.collapse(false);
  const selection = doc.getSelection();
  selection?.removeAllRanges();
  selection?.addRange(range);
}

function insertBurst(box: HTMLElement, burst: string, how: RichInsert): void {
  const doc = box.ownerDocument;
  try {
    if (how === 'paste') {
      const data = new DataTransfer();
      data.setData('text/plain', burst);
      box.dispatchEvent(new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: data }));
    } else {
      doc.execCommand?.('insertText', false, burst);
    }
  } catch {
    // Checked by the caller: a box that did not take the text gets the one-shot fallback.
  }
}

/**
 * Types `text` into the box in short bursts at human speed, replacing what is there.
 * Returns false when the box does not end up holding exactly `text`; the caller then falls back.
 */
export async function typeLikeAPerson(
  box: HTMLElement,
  text: string,
  speed: TypingSpeedRange,
  how: RichInsert,
  sleep: (ms: number) => Promise<void> = (ms) => new Promise((r) => setTimeout(r, ms)),
  rand: () => number = Math.random,
): Promise<boolean> {
  box.focus();
  let typed = '';
  for (const step of typingPlan(text, speed, rand)) {
    if (!box.isConnected) return false;
    if (box instanceof HTMLTextAreaElement) {
      setTextareaValue(box, step.typed);
    } else {
      // The first burst replaces any old text; later bursts go at the end.
      selectAllOrEnd(box, typed === '' && editorText(box).length > 0);
      insertBurst(box, step.typed.slice(typed.length), how);
    }
    typed = step.typed;
    if (step.delayMs > 0) await sleep(step.delayMs);
  }
  return editorText(box).trim() === text.trim();
}
