#!/usr/bin/env bash
#
# Wraps Silt.app in a disk image with the usual drag-to-Applications layout.
# The .dmg is what you actually hand to someone — the macOS analogue of an apk.
#
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="${APP_NAME:-Silt}"
VERSION="${VERSION:-0.1.0}"
BUILD_DIR="${BUILD_DIR:-build}"

APP="$BUILD_DIR/$APP_NAME.app"
DMG="$BUILD_DIR/$APP_NAME-$VERSION.dmg"

[ -d "$APP" ] || { echo "No $APP — run 'make app' first." >&2; exit 1; }

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

echo "==> Creating $DMG"
rm -f "$DMG"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING" \
    -ov -format UDZO \
    "$DMG" >/dev/null

IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep 'Developer ID Application' | head -1 | sed -E 's/.*"(.+)".*/\1/' || true)"
if [ -n "$IDENTITY" ]; then
    codesign --force --sign "$IDENTITY" "$DMG"
    echo "    disk image signed"
    echo "    next: make notarize"
else
    echo "    unsigned disk image — fine for you, Gatekeeper will block it elsewhere."
fi

echo "==> $DMG ($(du -h "$DMG" | cut -f1))"
