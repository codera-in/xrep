#!/usr/bin/env bash
# Builds XRep Studio, replaces /Applications/XRepMac.app with it, opens it, and waits until the
# local bridge answers /health. One line of output on success; exits non-zero if any step fails.
#   bash scripts/install-local.sh            build + install
#   bash scripts/install-local.sh --test     run swift test first, stop if it fails
set -euo pipefail
cd "$(dirname "$0")/.."

APP=/Applications/XRepMac.app
HEALTH=http://127.0.0.1:4789/health
WAIT_SECONDS=60

if [[ "${1:-}" == "--test" ]]; then
  result=$(swift test 2>&1 | grep -E "error:|✘|Test run with" | head -10)
  echo "$result"
  grep -q "passed" <<<"$result" || { echo "Tests failed; not installing." >&2; exit 1; }
fi

bash scripts/build-app.sh 2>&1 | tail -1
osascript -e 'quit app "XRepMac"' >/dev/null 2>&1 || true
sleep 2
rm -rf "$APP"
ditto build/XRepMac.app "$APP"
open "$APP"

for _ in $(seq 1 $((WAIT_SECONDS / 2))); do
  sleep 2
  if body=$(curl -fs "$HEALTH"); then
    echo "Installed and running: $body"
    exit 0
  fi
done
echo "XRepMac did not answer $HEALTH within ${WAIT_SECONDS}s" >&2
exit 1
