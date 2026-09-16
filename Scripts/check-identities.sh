#!/usr/bin/env bash
#
# Signs a throwaway copy of the app with every codesigning identity in the
# keychain and reports which ones macOS will actually accept.
#
# This exists because `codesign` reports a revoked certificate as a perfectly
# valid signature. Only Gatekeeper knows, and only at launch. This asks it
# ahead of time.
#
set -uo pipefail
cd "$(dirname "$0")/.."

APP="${1:-build/Silt.app}"
[ -d "$APP" ] || { echo "Build it first: make app" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# The loop below runs in a subshell, so the winner is passed out through a file.
CHOSEN="$TMP/chosen"

echo "Testing each identity against $APP"
echo

security find-identity -v -p codesigning | grep '"' | sed -E 's/.*"(.+)".*/\1/' |
while IFS= read -r identity; do
    [ -n "$identity" ] || continue
    rm -rf "$TMP/probe.app"
    ditto "$APP" "$TMP/probe.app"
    xattr -cr "$TMP/probe.app" 2>/dev/null || true

    if codesign --force --sign "$identity" "$TMP/probe.app" >/dev/null 2>&1; then
        assessment="$(spctl --assess --type execute --verbose=4 "$TMP/probe.app" 2>&1 || true)"
        case "$assessment" in
            *CSSMERR_TP_CERT_REVOKED*) verdict="REVOKED — will be blocked at launch" ;;
            *accepted*)                verdict="accepted by Gatekeeper" ;;
            *"not notarized"*)         verdict="usable here (not notarized, expected)" ;;
            *)                         verdict="usable locally (not notarized, so not shareable)" ;;
        esac
        case "$verdict" in
            usable*) [ -f "$CHOSEN" ] || printf '%s' "$identity" > "$CHOSEN" ;;
        esac
    else
        verdict="could not sign with it"
    fi
    printf '  %-52s %s\n' "$identity" "$verdict"
done

echo
if [ -s "$CHOSEN" ]; then
    cp "$CHOSEN" .signing-identity
    echo "Remembered in .signing-identity (untracked):"
    echo "  $(cat .signing-identity)"
    echo
    echo "'make install' will use it from now on. Change it by editing that"
    echo "file, deleting it, or passing SIGN_IDENTITY=\"<name>\" for one build."
else
    echo "No usable certificate found. Builds will be signed ad-hoc, which"
    echo "works on this Mac."
fi
