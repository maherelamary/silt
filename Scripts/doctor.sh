#!/usr/bin/env bash
#
# Prints everything needed to work out why macOS refused to launch the app.
# Run it and paste the output.
#
#   Scripts/doctor.sh                  # checks build/Silt.app
#   Scripts/doctor.sh /Applications/Silt.app
#
set -uo pipefail
cd "$(dirname "$0")/.."

APP="${1:-build/Silt.app}"

section() { printf '\n===== %s =====\n' "$1"; }

section "macOS"
sw_vers

section "signing identities in the keychain"
security find-identity -v -p codesigning

section "does the bundle exist"
if [ -d "$APP" ]; then
    ls -la "$APP/Contents"
else
    echo "$APP does not exist"
    exit 1
fi

section "extended attributes (quarantine shows up here)"
xattr -lr "$APP" 2>/dev/null | head -40 || echo "none"

section "what the signature says"
codesign -dvvv "$APP" 2>&1

section "is the signature valid"
codesign --verify --strict --deep --verbose=4 "$APP" 2>&1

section "what Gatekeeper thinks"
spctl --assess --type execute --verbose=4 "$APP" 2>&1

section "recent Gatekeeper / XProtect log entries"
log show --last 1h --style compact \
    --predicate 'eventMessage CONTAINS[c] "Silt" OR subsystem CONTAINS "xprotect" OR subsystem CONTAINS "syspolicy"' \
    2>/dev/null | tail -40 || echo "(none, or the log is not readable)"
