# XRep — Smart X Growth & Content Studio

Manifest V3 Chrome Extension (TypeScript + Vite + Vitest) with 6 parallel X (`x.com`) growth tracks, passive GraphQL interception, a 6-agent Content Studio, and an optional local Git + Claude Code session bridge.

## Setup
1. Install dependencies and build:
   ```bash
   npm install
   npm run build
   ```
2. Load `/Users/sedhu/Work/xrep/dist` as an unpacked extension in `chrome://extensions` (enable **Developer mode**).
3. Keep `x.com` signed in inside Chrome, then open the **XRep** Side Panel → **Settings & Queue**.
4. Add your **Anthropic API Key** (and optional **TypeSafe Jev Key**), set **Your X Handle**, fill in **Bio / What You're Building**, and click **Save Settings**.

## Local Git & Claude Session Bridge (Optional)
Run the localhost-only (`127.0.0.1:4789`) context bridge so **Hook Lab** and **Product Posts (2x/day)** can pull recent `git log` commits and `~/.claude/projects` session highlights (with automatic secret redaction):
```bash
npm run bridge
```
If the bridge is not running, XRep falls back to **Products You're Building** and **Manual Session / Dev Notes** in Settings.

## Development & Tests
```bash
npm run typecheck
npm run build
npm test
```
