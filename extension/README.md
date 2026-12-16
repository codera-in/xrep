# XRep — Smart X Growth & Content Studio

Manifest V3 Chrome Extension (TypeScript + Vite + Vitest) with 6 parallel X (`x.com`) growth tracks, passive GraphQL interception, a 6-agent Content Studio, and an optional local Git + Claude Code session bridge.

## Setup
1. Install dependencies and build:
   ```bash
   npm install
   npm run build
   ```
2. Load `extension/dist` (this repo's build folder, `/Users/sedhu/Work/xrep-public/extension/dist`) as an unpacked extension in `chrome://extensions` (enable **Developer mode**). If an older XRep entry points at a different folder (for example `/Users/sedhu/Work/xrep/dist`), remove it first so only one copy runs.
3. Keep `x.com` signed in inside Chrome, then open the **XRep** Side Panel → **Settings & Queue**.
4. Add your **Anthropic API Key** (and optional **TypeSafe Jev Key**), set **Your X Handle**, fill in **Bio / What You're Building**, and click **Save Settings**.

## Reply drafter (X and LinkedIn)
Open a reply on X or a comment on LinkedIn. An **X** mark appears on the box. Its overlay has **Draft now** and an **Auto-draft when I open a reply** switch (on by default). LinkedIn asks **Me (personal)** or your **Company page** first. The draft is typed into the box. You always click **Reply** or **Comment** yourself; the extension never sends.

It needs the Mac app (XRep Studio) running on `127.0.0.1:4789`. It checks the account's cooldown and daily reply cap before typing anything, and counts each typed reply toward the cap. If the Mac app is not reachable, nothing is typed.

Analytics (follower counts, follower-list scans, the X page watcher) is off. It is controlled by `analyticsEnabled` in config and defaults to `false`.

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
