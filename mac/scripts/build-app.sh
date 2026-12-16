#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
BIN_PATH="$BIN_DIR/XRepMac"

APP_DIR="$ROOT/build/XRepMac.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/XRepMac"
chmod +x "$APP_DIR/Contents/MacOS/XRepMac"

# App icon: Resources/AppIcon.icns, built from Resources/AppIcon.iconset with `iconutil -c icns`.
cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"

cat > "$APP_DIR/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleExecutable</key>
  <string>XRepMac</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>in.codera.xrepmac</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>in.codera.xrepmac</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>xrep</string>
      </array>
    </dict>
  </array>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>XRepMac</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
</dict>
</plist>
PLIST

# Sign with a named identity (XREP_SIGN_IDENTITY) so Keychain access survives rebuilds.
# Without one, the build is ad-hoc signed: each build gets a new signature and may lose access to saved keys.
# Without XREP_SIGN_IDENTITY, use the first Apple Development certificate on this Mac, if any.
if [ -z "${XREP_SIGN_IDENTITY:-}" ]; then
  XREP_SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | grep -m1 -o '"Apple Development: [^"]*"' | tr -d '"')"
fi
SIGN_IDENTITY="${XREP_SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "-" ]; then
  echo "WARNING: ad-hoc signing. Saved Keychain keys may not be readable after the next build." >&2
  echo "         Set XREP_SIGN_IDENTITY to a code-signing certificate name to fix this." >&2
fi
# A real identity gets hardened runtime and a secure timestamp, both needed for notarization.
if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --deep --entitlements "$ROOT/XRepMac.entitlements" --sign - "$APP_DIR"
else
  codesign --force --deep --options runtime --timestamp --entitlements "$ROOT/XRepMac.entitlements" --sign "$SIGN_IDENTITY" "$APP_DIR"
fi
codesign --verify --deep --strict "$APP_DIR"
echo "Built and signed ($SIGN_IDENTITY): $APP_DIR"
