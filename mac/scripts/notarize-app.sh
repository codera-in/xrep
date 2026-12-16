#!/bin/bash
# Notarizes the signed app with Apple, staples the ticket, and checks Gatekeeper.
# Run after: XREP_SIGN_IDENTITY="Developer ID Application: <Your Name> (<TEAM ID>)" ./scripts/build-app.sh
#
# One-time setup (you run this, with your Apple ID and an app-specific password from appleid.apple.com):
#   xcrun notarytool store-credentials XRepNotary --apple-id <apple-id> --team-id <TEAM ID> --password <app-specific-password>
#
# Override the profile name with XREP_NOTARY_PROFILE if you used a different one.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/build/XRepMac.app"
ZIP="$ROOT/build/XRepMac.zip"
PROFILE="${XREP_NOTARY_PROFILE:-XRepNotary}"

if [ ! -d "$APP_DIR" ]; then
  echo "No app at $APP_DIR. Run build-app.sh first." >&2
  exit 1
fi

if ! codesign -dv "$APP_DIR" 2>&1 | grep -q "Authority=Developer ID Application"; then
  echo "The app is not signed with a Developer ID Application identity. Rebuild with XREP_SIGN_IDENTITY set." >&2
  exit 1
fi

rm -f "$ZIP"
ditto -c -k --keepParent "$APP_DIR" "$ZIP"

if [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
  # CI: credentials come from the environment, not a saved profile.
  echo "Submitting to Apple notary with environment credentials. This usually takes a few minutes."
  xcrun notarytool submit "$ZIP" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD" --wait
else
  echo "Submitting to Apple notary (profile: $PROFILE). This usually takes a few minutes."
  xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
fi

xcrun stapler staple "$APP_DIR"
xcrun stapler validate "$APP_DIR"
spctl --assess --type execute --verbose "$APP_DIR"
rm -f "$ZIP"
echo "Notarized and stapled: $APP_DIR"
