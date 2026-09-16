#!/usr/bin/env bash
#
# Submits the disk image to Apple, waits for the verdict, and staples the
# ticket so it opens offline. Without this, macOS refuses the app on any Mac
# other than the one that built it.
#
# One-time setup — store an app-specific password in the keychain:
#
#   xcrun notarytool store-credentials silt-notary \
#       --apple-id you@example.com \
#       --team-id YOUR_TEAM_ID \
#       --password xxxx-xxxx-xxxx-xxxx
#
# The app-specific password comes from appleid.apple.com, not your Apple ID
# password. Needs a paid Apple Developer account.
#
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="${APP_NAME:-Silt}"
VERSION="${VERSION:-0.1.0}"
BUILD_DIR="${BUILD_DIR:-build}"
PROFILE="${NOTARY_PROFILE:-silt-notary}"

DMG="$BUILD_DIR/$APP_NAME-$VERSION.dmg"
[ -f "$DMG" ] || { echo "No $DMG — run 'make dmg' first." >&2; exit 1; }

echo "==> Submitting to Apple (this usually takes a few minutes)"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait

echo "==> Stapling"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "==> $DMG is notarized and ready to hand out"
