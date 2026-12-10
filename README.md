# XRep

One product, two parts:

- **`extension/`**: the Chrome extension. It runs jobs in your browser on X and LinkedIn and reports platform warnings. It does not decide limits.
- **`mac/`**: the Mac app (XRep Studio). It owns caps, cooldowns, strike counts and pause state. It serves the local bridge on `127.0.0.1:4789` and posts a notification when a warning pauses the account.

The extension polls the Mac app for jobs. When X or LinkedIn shows a rate limit or verification check, the extension reports it, and the Mac app counts a strike and pauses dispatch.

## Build

- Extension: `cd extension && npm ci && npm run build` (tests: `npm test`).
- Mac app: `cd mac && ./scripts/build-app.sh` (tests: `swift test`).

Installers are not committed. Build them locally and attach them to a release.
