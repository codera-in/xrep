import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { execFileSync } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const DEFAULT_PORT = Number(process.env.XREP_BRIDGE_PORT || 4789);
const DEFAULT_WORK_DIR = process.env.XREP_WORK_DIR || path.join(os.homedir(), 'Work');
const DEFAULT_CLAUDE_DIR = process.env.XREP_CLAUDE_DIR || path.join(os.homedir(), '.claude', 'projects');
const DEFAULT_ANTIGRAVITY_DIR =
  process.env.XREP_ANTIGRAVITY_DIR || path.join(os.homedir(), '.gemini', 'antigravity', 'brain');

export function redactSecrets(input) {
  if (!input) return '';
  return String(input)
    .replace(/sk-ant-[A-Za-z0-9_-]{8,}/g, '[REDACTED_ANTHROPIC_KEY]')
    .replace(/\bsk-[A-Za-z0-9_-]{16,}\b/g, '[REDACTED_KEY]')
    .replace(/\bghp_[A-Za-z0-9]{16,}\b/g, '[REDACTED_GITHUB_TOKEN]')
    .replace(/\bAIza[0-9A-Za-z_-]{20,}\b/g, '[REDACTED_GOOGLE_KEY]')
    .replace(/Bearer\s+[A-Za-z0-9._-]{12,}/gi, 'Bearer [REDACTED]')
    .replace(/^([A-Z0-9_]{3,}\s*=\s*)(?!\[REDACTED)(\S+)$/gm, '$1[REDACTED]');
}

function detectTechStack(repoDir) {
  const stack = [];
  const pkgPath = path.join(repoDir, 'package.json');
  if (fs.existsSync(pkgPath)) {
    try {
      const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8'));
      const deps = { ...(pkg.dependencies || {}), ...(pkg.devDependencies || {}) };
      for (const name of ['typescript', 'vite', 'react', 'next', 'vue', 'svelte', 'tailwindcss', 'vitest', 'electron']) {
        if (deps[name]) stack.push(name);
      }
    } catch {
      // ignore invalid package.json
    }
  }
  if (fs.existsSync(path.join(repoDir, 'Package.swift'))) stack.push('swift');
  if (fs.existsSync(path.join(repoDir, 'Cargo.toml'))) stack.push('rust');
  if (fs.existsSync(path.join(repoDir, 'pyproject.toml')) || fs.existsSync(path.join(repoDir, 'requirements.txt'))) {
    stack.push('python');
  }
  return stack.slice(0, 6);
}

export function collectRepoContext(workDir = DEFAULT_WORK_DIR, days = 3) {
  if (!workDir || !fs.existsSync(workDir)) return [];
  const repos = [];
  let entries = [];
  try {
    entries = fs.readdirSync(workDir, { withFileTypes: true });
  } catch {
    return [];
  }

  for (const entry of entries) {
    if (!entry.isDirectory()) continue;
    const repoDir = path.join(workDir, entry.name);
    if (!fs.existsSync(path.join(repoDir, '.git'))) continue;
    try {
      const out = execFileSync(
        'git',
        ['log', `--since=${days} days ago`, '--pretty=format:%s', '-n', '10'],
        { cwd: repoDir, encoding: 'utf8', timeout: 2500 },
      );
      const commits = out
        .split('\n')
        .map((s) => redactSecrets(s.trim()))
        .filter(Boolean);
      if (commits.length === 0) continue;
      repos.push({
        name: entry.name,
        recentCommits: commits,
        techStack: detectTechStack(repoDir),
      });
    } catch {
      // ignore repos with no commits or git errors
    }
  }
  return repos.slice(0, 8);
}

export function collectClaudeHighlights(claudeDir = DEFAULT_CLAUDE_DIR, days = 3) {
  if (!claudeDir || !fs.existsSync(claudeDir)) return [];
  const cutoffMs = Date.now() - days * 24 * 3600 * 1000;
  const files = [];

  function walk(dir, depth = 0) {
    if (depth > 3) return;
    let items = [];
    try {
      items = fs.readdirSync(dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const item of items) {
      const full = path.join(dir, item.name);
      if (item.isDirectory()) {
        walk(full, depth + 1);
      } else if (item.isFile() && item.name.endsWith('.jsonl')) {
        try {
          const stat = fs.statSync(full);
          if (stat.mtimeMs >= cutoffMs) {
            files.push({ full, mtimeMs: stat.mtimeMs });
          }
        } catch {
          // ignore
        }
      }
    }
  }

  walk(claudeDir);
  files.sort((a, b) => b.mtimeMs - a.mtimeMs);

  const highlights = [];
  for (const f of files.slice(0, 12)) {
    try {
      const raw = fs.readFileSync(f.full, 'utf8');
      const lines = raw.split('\n').filter(Boolean);
      for (const line of lines) {
        if (highlights.length >= 15) break;
        try {
          const obj = JSON.parse(line);
          const role = obj.type || obj.role || obj.message?.role;
          if (role !== 'user') continue;
          const content = obj.message?.content ?? obj.content;
          let text = '';
          if (typeof content === 'string') {
            text = content;
          } else if (Array.isArray(content)) {
            text = content
              .filter((b) => b && b.type === 'text' && typeof b.text === 'string')
              .map((b) => b.text)
              .join(' ');
          }
          const cleaned = redactSecrets(text.replace(/\s+/g, ' ').trim());
          if (cleaned.length >= 18 && !cleaned.startsWith('<')) {
            highlights.push(cleaned.slice(0, 180));
          }
        } catch {
          // skip malformed jsonl line
        }
      }
    } catch {
      // ignore unreadable file
    }
  }
  return highlights.slice(0, 15);
}

export function collectAntigravityHighlights(brainDir = DEFAULT_ANTIGRAVITY_DIR, days = 3) {
  if (!brainDir || !fs.existsSync(brainDir)) return [];
  const cutoffMs = Date.now() - days * 24 * 3600 * 1000;
  let dirs = [];
  try {
    dirs = fs
      .readdirSync(brainDir, { withFileTypes: true })
      .filter((d) => d.isDirectory())
      .map((d) => {
        const full = path.join(brainDir, d.name);
        return { full, mtimeMs: fs.statSync(full).mtimeMs };
      })
      .sort((a, b) => b.mtimeMs - a.mtimeMs);
  } catch {
    return [];
  }

  const highlights = [];
  for (const dir of dirs.slice(0, 10)) {
    if (highlights.length >= 15) break;
    const transcript = path.join(dir.full, '.system_generated', 'logs', 'transcript.jsonl');
    if (fs.existsSync(transcript)) {
      try {
        const lines = fs.readFileSync(transcript, 'utf8').split('\n').filter(Boolean);
        for (const line of lines) {
          if (highlights.length >= 15) break;
          try {
            const obj = JSON.parse(line);
            const role = obj.role || obj.type || '';
            if (role !== 'user' && role !== 'user_request') continue;
            const text = obj.text || obj.content || '';
            const cleaned = redactSecrets(String(text).replace(/\s+/g, ' ').trim());
            if (cleaned.length >= 12 && !cleaned.startsWith('<')) {
              highlights.push(`[Antigravity] ${cleaned.slice(0, 160)}`);
            }
          } catch {
            // skip malformed line
          }
        }
      } catch {
        // ignore
      }
    }
    try {
      for (const f of fs.readdirSync(dir.full)) {
        if (highlights.length >= 15) break;
        if (!f.endsWith('.md')) continue;
        const fullMd = path.join(dir.full, f);
        if (fs.statSync(fullMd).mtimeMs < cutoffMs) continue;
        const firstLine = fs.readFileSync(fullMd, 'utf8').split('\n').find((l) => l.trim()) || f;
        const cleaned = redactSecrets(firstLine.trim());
        if (cleaned.length >= 6) {
          highlights.push(`[Antigravity Doc] ${cleaned.slice(0, 150)}`);
        }
      }
    } catch {
      // ignore
    }
  }
  return highlights.slice(0, 15);
}

export function buildContext(
  days = 3,
  workDir = DEFAULT_WORK_DIR,
  claudeDir = DEFAULT_CLAUDE_DIR,
  antigravityDir = DEFAULT_ANTIGRAVITY_DIR,
) {
  return {
    repos: collectRepoContext(workDir, days),
    claudeHighlights: [
      ...collectClaudeHighlights(claudeDir, days),
      ...collectAntigravityHighlights(antigravityDir, days),
    ].slice(0, 20),
    generatedAt: Date.now(),
  };
}

export function startBridgeServer(port = DEFAULT_PORT) {
  const server = http.createServer((req, res) => {
    res.setHeader('Access-Control-Allow-Origin', '*');
    res.setHeader('Access-Control-Allow-Methods', 'GET, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Content-Type');
    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }

    const reqUrl = new URL(req.url || '/', `http://127.0.0.1:${port}`);
    if (reqUrl.pathname === '/health') {
      const repos = collectRepoContext(DEFAULT_WORK_DIR, 7);
      const claudeHighlights = collectClaudeHighlights(DEFAULT_CLAUDE_DIR, 7);
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(
        JSON.stringify({
          ok: true,
          reposFound: repos.length,
          sessionsFound: claudeHighlights.length,
        }),
      );
      return;
    }

    if (reqUrl.pathname === '/context') {
      const days = Math.max(1, Math.min(14, Number(reqUrl.searchParams.get('days')) || 3));
      const ctx = buildContext(days);
      res.writeHead(200, { 'Content-Type': 'application/json' });
      res.end(JSON.stringify(ctx));
      return;
    }

    res.writeHead(404, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ ok: false, error: 'Not found' }));
  });

  server.listen(port, '127.0.0.1', () => {
    console.log(`XRep Context Bridge listening on http://127.0.0.1:${port}`);
  });
  return server;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  startBridgeServer();
}
