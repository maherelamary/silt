#!/usr/bin/env bash
#
# Compiles a universal release binary and assembles Silt.app around it:
# icon, Info.plist, signature. This is the macOS equivalent of assembleRelease.
#
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="${APP_NAME:-Silt}"
BUNDLE_ID="${BUNDLE_ID:-com.maherelamary.silt}"
VERSION="${VERSION:-0.1.0}"
COPYRIGHT="${COPYRIGHT:-Maher EL-Amary}"
BUILD_DIR="${BUILD_DIR:-build}"
UNIVERSAL="${UNIVERSAL:-1}"

APP="$BUILD_DIR/$APP_NAME.app"

ARCH_FLAGS=()
if [ "$UNIVERSAL" = "1" ]; then
    # Apple Silicon and Intel in one binary, the way a shipped Mac app is built.
    ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

echo "==> Compiling (release${UNIVERSAL:+, universal})"
swift build -c release "${ARCH_FLAGS[@]}"
BIN_DIR="$(swift build -c release "${ARCH_FLAGS[@]}" --show-bin-path)"

echo "==> Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
printf 'APPL????' > "$APP/Contents/PkgInfo"

ICON_KEY=""
if [ -d "Resources/$APP_NAME.iconset" ] || [ -d "Resources/AppIcon.iconset" ]; then
    iconutil -c icns "Resources/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
    ICON_KEY="    <key>CFBundleIconFile</key><string>AppIcon</string>"
    echo "    icon embedded"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
$ICON_KEY
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>$COPYRIGHT</string>
</dict>
</plist>
PLIST

echo "==> Signing"

# Stray extended attributes (Finder tags, quarantine flags, resource forks
# picked up along the way) make a bundle unsignable or silently invalidate the
# signature afterwards. Clearing them first is the single most common fix for
# "this app is damaged" and "contains malware" launch failures.
xattr -cr "$APP" 2>/dev/null || true

find_identity() {
    security find-identity -v -p codesigning 2>/dev/null \
        | grep "$1" | head -1 | sed -E 's/.*"(.+)".*/\1/' || true
}

# Three tiers, best first.
#   Developer ID Application — the only one that can be notarized and handed out
#   Apple Development        — local use, but a STABLE identity, so the login
#                              item and any keychain access survive rebuilds
#   ad-hoc                   — a fresh identity every build; macOS treats each
#                              rebuild as a different app
DEVELOPER_ID="$(find_identity 'Developer ID Application')"
DEVELOPMENT="$(find_identity 'Apple Development')"

# A certificate chosen by `make identities` is remembered here. Without it the
# automatic choice is just the first match in the keychain, which is no good
# when one of them is revoked.
if [ -z "${SIGN_IDENTITY:-}" ] && [ -s .signing-identity ]; then
    SIGN_IDENTITY="$(cat .signing-identity)"
fi

# SIGN_IDENTITY=... overrides everything, for a one-off build.
if [ -n "${SIGN_IDENTITY:-}" ]; then
    # --options runtime and --timestamp are harmless on a development cert and
    # required on a Developer ID one, so they are always passed.
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
    echo "    signed with: $SIGN_IDENTITY"
elif [ -n "$DEVELOPER_ID" ]; then
    # Hardened runtime and a secure timestamp are both required by notarization.
    codesign --force --options runtime --timestamp --sign "$DEVELOPER_ID" "$APP"
    echo "    signed with Developer ID — this build can be notarized and shared"
    echo "    $DEVELOPER_ID"
elif [ -n "$DEVELOPMENT" ]; then
    codesign --force --sign "$DEVELOPMENT" "$APP"
    echo "    signed with a development certificate — fine on this Mac,"
    echo "    but Gatekeeper will refuse it on anyone else's."
    echo "    $DEVELOPMENT"
    echo "    To share it you need a 'Developer ID Application' certificate,"
    echo "    created by the Account Holder of your Apple Developer team."
else
    codesign --force --sign - "$APP"
    echo "    no certificate found — signed ad-hoc, this Mac only."
fi

echo "==> Verifying"

# Note the pipeline trap: `if codesign ... | sed` tests sed's exit status, not
# codesign's, so it always looks like it passed. Capture, then check.
if VERIFY="$(codesign --verify --strict --verbose=2 "$APP" 2>&1)"; then
    echo "$VERIFY" | sed 's/^/    /'
    echo "    signature is structurally valid"
else
    echo "$VERIFY" | sed 's/^/    /' >&2
    echo "    SIGNATURE IS INVALID — macOS will refuse to launch this." >&2
    exit 1
fi

# A structurally valid signature made with a REVOKED certificate passes
# everything above and is then hard-blocked at launch, with a dialog claiming
# the app contains malware. Revocation is how Apple kills genuinely malicious
# signed software, so the same machinery fires for a revoked developer cert.
# Only spctl surfaces it, and only as this error code.
ASSESS="$(spctl --assess --type execute --verbose=4 "$APP" 2>&1 || true)"
echo "$ASSESS" | sed 's/^/    /'

if printf '%s' "$ASSESS" | grep -q 'CSSMERR_TP_CERT_REVOKED'; then
    echo
    echo "    !! That certificate has been REVOKED." >&2
    echo "    !! Anything signed with it is blocked at launch, whatever the" >&2
    echo "    !! dialog claims about malware." >&2
    echo "    Re-signing ad-hoc, which has no certificate to revoke." >&2
    xattr -cr "$APP" 2>/dev/null || true
    codesign --force --sign - "$APP"
    echo "    re-signed ad-hoc — this build will launch, on this Mac only."
    echo "    Run 'make identities' to find a certificate that still works."
fi

echo "==> Built $APP"
