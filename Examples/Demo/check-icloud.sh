#!/bin/sh
# Does the identifier survive when the app is deleted? On a real iPhone signed in to iCloud, unlocked and connected.
#
#   Examples/Demo/check-icloud.sh <device identifier> <team identifier> <bundle identifier> [user]
#
# With the user of an earlier run, only the second half: a new installation must find it again.
#
# Registers the bundle identifier in your Apple developer account, installs the demo, deletes it, installs it again,
# and leaves the iPhone without it.
set -eu
cd "$(dirname "$0")"
device=$1 team=$2 bundle=$3
build=../../build/icloud
xcodebuild -project Demo.xcodeproj -scheme Demo -destination "id=$device" -derivedDataPath "$build" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$team" PRODUCT_BUNDLE_IDENTIFIER="$bundle" build -quiet
app=$build/Build/Products/Debug-iphoneos/Demo.app

# Runs the demo, once the iPhone is unlocked, for some time and prints the identifiers it shows.
run() {
  tries=0
  while :; do
    xcrun devicectl device process launch --device "$device" --console --terminate-existing "$bundle" -agree YES >"$build/run.log" 2>&1 &
    launcher=$!
    sleep 8
    grep -q "Locked" "$build/run.log" || break
    tries=$((tries + 1))
    [ "$tries" -gt 1 ] || echo "Waiting: unlock the iPhone"
    [ "$tries" -lt 200 ] || exit 1
  done
  sleep "$1"
  kill "$launcher" 2>/dev/null || true
  grep '^user=' "$build/run.log" || { cat "$build/run.log"; exit 1; }
}
last_user() { sed -n 's/^user=\([0-9a-f-]*\).*/\1/p' "$build/run.log" | tail -1; }

if [ -n "${4:-}" ]; then
  before=$4
else
  xcrun devicectl device uninstall app --device "$device" "$bundle" >/dev/null 2>&1 || true
  xcrun devicectl device install app --device "$device" "$app" >/dev/null
  echo "First installation"
  # The identifier goes to iCloud after one minute.
  run 120
  before=$(last_user)
fi
xcrun devicectl device uninstall app --device "$device" "$bundle" >/dev/null 2>&1 || true
xcrun devicectl device install app --device "$device" "$app" >/dev/null
echo "Second installation"
run 120
after=$(last_user)
xcrun devicectl device uninstall app --device "$device" "$bundle" >/dev/null
if [ "$before" = "$after" ]; then echo "SAME user: $after"; else echo "DIFFERENT users: $before, then $after"; exit 1; fi
