import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { describe, expect, it } from 'vitest';
import {
  buildContext,
  collectAntigravityHighlights,
  collectClaudeHighlights,
  collectRepoContext,
  redactSecrets,
} from '../bridge/server.mjs';

describe('local context bridge', () => {
  it('redacts API keys, bearer tokens, and env secrets', () => {
    const raw = [
      'ANTHROPIC_API_KEY=sk-ant-api03-secretvalue12345',
      'Authorization: Bearer mysecrettokenvalue12345',
      'ghp_1234567890abcdef1234567890abcdef',
    ].join('\n');
    const clean = redactSecrets(raw);
    expect(clean).not.toContain('secretvalue12345');
    expect(clean).not.toContain('mysecrettokenvalue12345');
    expect(clean).not.toContain('ghp_1234567890');
    expect(clean).toContain('[REDACTED_ANTHROPIC_KEY]');
    expect(clean).toContain('Bearer [REDACTED]');
    expect(clean).toContain('[REDACTED_GITHUB_TOKEN]');
  });

  it('collects git repo commits and Claude session highlights from directories', () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'xrep-bridge-'));
    const claudeDir = path.join(tmp, 'claude-proj');
    fs.mkdirSync(claudeDir, { recursive: true });
    fs.writeFileSync(
      path.join(claudeDir, 'session1.jsonl'),
      [
        JSON.stringify({ type: 'user', message: { role: 'user', content: 'Build the GraphQL interceptor with sk-ant-secret1234567890' } }),
        JSON.stringify({ type: 'assistant', message: { role: 'assistant', content: 'Done' } }),
      ].join('\n'),
    );

    const highlights = collectClaudeHighlights(claudeDir, 3);
    expect(highlights.length).toBe(1);
    expect(highlights[0]).toContain('Build the GraphQL interceptor');
    expect(highlights[0]).not.toContain('sk-ant-secret1234567890');

    const repos = collectRepoContext('/Users/sedhu/Work', 7);
    expect(Array.isArray(repos)).toBe(true);

    const agyBrain = path.join(tmp, 'agy-brain');
    const convLogs = path.join(agyBrain, 'conv-1', '.system_generated', 'logs');
    fs.mkdirSync(convLogs, { recursive: true });
    fs.writeFileSync(
      path.join(convLogs, 'transcript.jsonl'),
      JSON.stringify({ role: 'user', text: 'Include Antigravity sessions alongside Claude' }) + '\n',
    );
    fs.writeFileSync(path.join(agyBrain, 'conv-1', 'walkthrough.md'), '# Walkthrough: XRepMac\nDone\n');

    const agyHighlights = collectAntigravityHighlights(agyBrain, 3);
    expect(agyHighlights.some((h) => h.includes('[Antigravity] Include Antigravity sessions'))).toBe(true);
    expect(agyHighlights.some((h) => h.includes('[Antigravity Doc] # Walkthrough: XRepMac'))).toBe(true);

    const ctx = buildContext(3, tmp, claudeDir, agyBrain);
    expect(ctx.claudeHighlights.length).toBe(3);
    expect(typeof ctx.generatedAt).toBe('number');

    fs.rmSync(tmp, { recursive: true, force: true });
  });
});
