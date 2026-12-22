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

pkill -x CallScribe 2>/dev/null || true
rm -rf /Applications/CallScribe.app
ditto "$TMP/app/CallScribe.app" /Applications/CallScribe.app
open /Applications/CallScribe.app
echo "installed $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' /Applications/CallScribe.app/Contents/Info.plist) to /Applications/CallScribe.app"
