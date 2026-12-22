#!/usr/bin/env bash
# Installs the latest CallScribe release from GitHub into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/cafesean/callscribe/main/scripts/install.sh | bash
#
# Downloads the release zip and its .sha256, checks the checksum, replaces
# /Applications/CallScribe.app and starts it.
set -euo pipefail

REPO="cafesean/callscribe"
TAG="${CALLSCRIBE_VERSION:-latest}"
if [[ "$TAG" == "latest" ]]; then
  BASE="https://github.com/$REPO/releases/latest/download"
else
  BASE="https://github.com/$REPO/releases/download/$TAG"
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL -o "$TMP/CallScribe.zip" "$BASE/CallScribe.zip"
curl -fsSL -o "$TMP/CallScribe.zip.sha256" "$BASE/CallScribe.zip.sha256"
(cd "$TMP" && shasum -a 256 -c CallScribe.zip.sha256)

ditto -x -k "$TMP/CallScribe.zip" "$TMP/app"
codesign --verify --deep --strict "$TMP/app/CallScribe.app"

# Never cut a call: wait while CallScribe is recording (newest session has no end time).
recording() {
  local dir="$HOME/Library/Application Support/CallScribe/Recordings"
  local last
  pgrep -x CallScribe >/dev/null || return 1
  last="$(ls -td "$dir"/*/ 2>/dev/null | head -1)"
  [[ -n "$last" && -f "$last/session.json" ]] || return 1
  ! grep -q '"ended"' "$last/session.json"
}
if recording; then
  echo "CallScribe is recording a call; installing when it stops (Ctrl-C to cancel)"
  while recording; do sleep 10; done
fi

# Quit politely so any open files are closed, then make sure it is gone.
osascript -e 'tell application "CallScribe" to quit' 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x CallScribe >/dev/null || break; sleep 1; done
pkill -x CallScribe 2>/dev/null || true
rm -rf /Applications/CallScribe.app
ditto "$TMP/app/CallScribe.app" /Applications/CallScribe.app
open /Applications/CallScribe.app
echo "installed $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' /Applications/CallScribe.app/Contents/Info.plist) to /Applications/CallScribe.app"
