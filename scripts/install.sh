#!/usr/bin/env bash
# Installs the latest HyprVox (formerly CallScribe) release from GitHub into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/cafesean/callscribe/main/scripts/install.sh | bash
#
# Downloads the release zip and its .sha256, checks the checksum, replaces
# /Applications/HyprVox.app and starts it. An old /Applications/CallScribe.app is quit and moved
# to the Trash (never deleted outright).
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
# Releases before the rename only have CallScribe.zip (holding CallScribe.app).
ZIP=HyprVox.zip
if ! curl -fsSL -o "$TMP/$ZIP" "$BASE/$ZIP" 2>/dev/null; then
  ZIP=CallScribe.zip
  curl -fsSL -o "$TMP/$ZIP" "$BASE/$ZIP"
fi
curl -fsSL -o "$TMP/$ZIP.sha256" "$BASE/$ZIP.sha256"
(cd "$TMP" && shasum -a 256 -c "$ZIP.sha256")

ditto -x -k "$TMP/$ZIP" "$TMP/app"
NAME=HyprVox.app
[[ -d "$TMP/app/$NAME" ]] || NAME=CallScribe.app
codesign --verify --deep --strict "$TMP/app/$NAME"

# Never cut a call: wait while the app is recording (newest session has no end time).
# The executable is still called CallScribe, and recordings stay in the CallScribe folder.
recording() {
  local dir="$HOME/Library/Application Support/CallScribe/Recordings"
  local last
  pgrep -x CallScribe >/dev/null || return 1
  last="$(ls -td "$dir"/*/ 2>/dev/null | head -1)"
  [[ -n "$last" && -f "$last/session.json" ]] || return 1
  ! grep -q '"ended"' "$last/session.json"
}
if recording; then
  echo "HyprVox is recording a call; installing when it stops (Ctrl-C to cancel)"
  while recording; do sleep 10; done
fi

# Quit politely so any open files are closed, then make sure it is gone. The bundle id is the
# same for CallScribe.app and HyprVox.app.
if pgrep -x CallScribe >/dev/null; then
  osascript -e 'tell application id "io.github.cafesean.CallScribe" to quit' 2>/dev/null || true
fi
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x CallScribe >/dev/null || break; sleep 1; done
pkill -x CallScribe 2>/dev/null || true

# The app before the rename: move it to the Trash so the user can still get it back.
if [[ "$NAME" == HyprVox.app && -d /Applications/CallScribe.app ]]; then
  if ! osascript -e 'tell application "Finder" to delete (POSIX file "/Applications/CallScribe.app" as alias)' >/dev/null; then
    mv /Applications/CallScribe.app "$HOME/.Trash/CallScribe-$(date +%Y%m%d-%H%M%S).app"
  fi
  echo "moved /Applications/CallScribe.app to the Trash"
fi

rm -rf "/Applications/$NAME"
ditto "$TMP/app/$NAME" "/Applications/$NAME"
open "/Applications/$NAME"
echo "installed $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "/Applications/$NAME/Contents/Info.plist") to /Applications/$NAME"
