#!/usr/bin/env bash
#
# Quits a running copy of the app before a new one takes its place. Opening an
# app that is already running only brings the old one forward, so without this
# the new version would not start until the next login.
#
# It asks, the way "Quit Silt" in the app's own menu does. Nothing is killed.
set -euo pipefail

APP_NAME="${APP_NAME:-Silt}"
BUNDLE_ID="${BUNDLE_ID:-com.maherelamary.silt}"

# Goes through AppKit because an Apple event would need the Automation
# permission. `make run` has no bundle id, so a copy run from source stays open.
copies() {
    osascript -l JavaScript - "$BUNDLE_ID" "$1" <<'JS'
ObjC.import("AppKit")
function run([bundleID, action]) {
    const apps = $.NSRunningApplication.runningApplicationsWithBundleIdentifier(bundleID)
    for (let i = 0; i < apps.count && action === "quit"; i++) apps.objectAtIndex(i).terminate
    return apps.count
}
JS
}

[ "$(copies count)" = "0" ] && exit 0

echo "==> Quitting the running $APP_NAME"
copies quit > /dev/null
for _ in $(seq 20); do
    [ "$(copies count)" = "0" ] && exit 0
    sleep 0.5
done
echo "$APP_NAME is still running. If it is wiping or deleting something, it quits once that is done." >&2
echo "Try again in a moment. Nothing was installed." >&2
exit 1
