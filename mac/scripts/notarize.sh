#!/usr/bin/env bash
set -euo pipefail

# Usage:
#   TEAM_ID="YOUR_TEAM_ID" NOTARY_PROFILE="AC_PASSWORD" ./scripts/notarize.sh /path/to/XRepMac.app
#
# Notes:
# - For direct distribution: sign with "Developer ID Application: ... ($TEAM_ID)" + XRepMac.entitlements,
#   zip the .app, submit to Apple Notary, and staple.
# - For Mac App Store: open Package.swift in Xcode, add an App target with XRepMac.entitlements,
#   and Archive -> Distribute App -> App Store Connect.

APP_PATH="${1:-}"
if [[ -z "$APP_PATH" || ! -d "$APP_PATH" ]]; then
  echo "Usage: TEAM_ID=... NOTARY_PROFILE=... $0 /path/to/XRepMac.app"
  exit 1
fi

TEAM_ID="${TEAM_ID:?Set TEAM_ID to your Apple Developer Team ID}"
NOTARY_PROFILE="${NOTARY_PROFILE:-notary}"
ZIP_PATH="/tmp/XRepMac-notarize.zip"

echo "1) Signing $APP_PATH with Developer ID + Hardened Runtime + MAS Sandbox entitlements..."
codesign --force --deep --options runtime \
  --entitlements "$(dirname "$0")/../XRepMac.entitlements" \
  --sign "Developer ID Application ($TEAM_ID)" \
  "$APP_PATH"

echo "2) Creating zip archive..."
rm -f "$ZIP_PATH"
ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"

echo "3) Submitting to Apple Notary..."
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait

echo "4) Stapling ticket..."
xcrun stapler staple "$APP_PATH"
echo "Done! $APP_PATH is signed, notarized, and stapled."
