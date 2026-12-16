// @vitest-environment jsdom
import { describe, expect, it } from 'vitest';
import { typeLikeAPerson, typingPlan } from '../src/content/humanTyping';

const SPEED = { minMs: 35, maxMs: 95 };

/** A repeatable stand-in for Math.random. */
function seeded(seed = 7): () => number {
  let s = seed;
  return () => {
    s = (s * 16807) % 2147483647;
    return (s - 1) / 2147483646;
  };
}

describe('human typing', () => {
  it('types in bursts of 1-3 keys that build up the exact text', () => {
    const text = 'shipping a mac app in swiftui, solo. wild ride 🚀';
    const plan = typingPlan(text, SPEED, seeded());
    expect(plan[plan.length - 1].typed).toBe(text);
    let before = '';
    for (const step of plan) {
      expect(step.typed.startsWith(before)).toBe(true);
      expect(step.typed.length - before.length).toBeGreaterThanOrEqual(1);
      expect(step.typed.length - before.length).toBeLessThanOrEqual(3);
      before = step.typed;
    }
  });

  it('takes human time: at least the minimum per key, with pauses after punctuation', () => {
    const text = 'hello there, friend. how is it going?';
    const plan = typingPlan(text, SPEED, seeded());
    const total = plan.reduce((sum, s) => sum + s.delayMs, 0);
    expect(total).toBeGreaterThanOrEqual(text.length * SPEED.minMs);
    const afterComma = plan.find((s) => s.typed.endsWith(','));
    if (afterComma) expect(afterComma.delayMs).toBeGreaterThanOrEqual(180);
  });

  it('a typing speed of 0 inserts everything at once', () => {
    expect(typingPlan('abc', { minMs: 0, maxMs: 0 })).toEqual([{ typed: 'abc', delayMs: 0 }]);
  });

  it('fills a textarea step by step, replacing old text, and waits between bursts', async () => {
    const box = document.createElement('textarea');
    box.value = 'old draft';
    document.body.appendChild(box);
    const seen: string[] = [];
    box.addEventListener('input', () => seen.push(box.value));
    const waits: number[] = [];
    const ok = await typeLikeAPerson(box, 'new reply here', SPEED, 'paste', async (ms) => {
      waits.push(ms);
    }, seeded());
    expect(ok).toBe(true);
    expect(box.value).toBe('new reply here');
    expect(seen.length).toBeGreaterThan(3);
    expect(seen.every((v) => 'new reply here'.startsWith(v))).toBe(true);
    expect(waits.every((ms) => ms >= SPEED.minMs)).toBe(true);
    box.remove();
  });

  it('reports failure when a rich box does not take the text, so the caller falls back', async () => {
    const box = document.createElement('div');
    box.contentEditable = 'true';
    document.body.appendChild(box);
    // jsdom has no editor to handle the paste, so nothing lands.
    const ok = await typeLikeAPerson(box, 'hi there', SPEED, 'paste', async () => {}, seeded());
    expect(ok).toBe(false);
    box.remove();
  });
});
