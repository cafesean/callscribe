#!/usr/bin/env bash
# Builds HyprVox.app (formerly CallScribe.app) with SwiftPM, signs it and zips it for a release.
#
#   scripts/build-app.sh            build dist/HyprVox.app, dist/HyprVox.zip (+ .sha256)
#   scripts/build-app.sh --install  also copy it to /Applications
#
# dist/CallScribe.zip (+ .sha256) is the same zip under the old name, so release links and
# install one-liners from before the rename keep working. The executable inside stays CallScribe.
#
# Signing: set CALLSCRIBE_SIGN_IDENTITY to a codesigning identity (name or SHA-1). When unset, the
# first "Apple Development" identity in your keychain is used. A stable identity keeps the
# microphone and system-audio permissions across rebuilds; an ad hoc signature ("-") resets
# them on every build.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="$ROOT/dist/HyprVox.app"

scripts/fetch-transcribe.sh
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/CallScribe" "$APP/Contents/MacOS/CallScribe"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# transcribe.cpp framework.
mkdir -p "$APP/Contents/Frameworks"
cp -R "$BIN_DIR/CTranscribe.framework" "$APP/Contents/Frameworks/"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/CallScribe"

# SwiftPM resource bundles from dependencies.
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
  cp -R "$bundle" "$APP/Contents/Resources/"
done
shopt -u nullglob

IDENTITY="${CALLSCRIBE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
fi
if [[ -z "$IDENTITY" ]]; then
  echo "warning: no signing identity found; signing ad hoc (permissions reset on each build)" >&2
  IDENTITY="-"
fi
codesign --force --deep --timestamp=none --sign "$IDENTITY" "$APP"
codesign --verify --verbose=1 "$APP"
echo "built $APP"

# Release zips: HyprVox.zip, and the same bytes as CallScribe.zip for old links.
(
  cd "$ROOT/dist"
  rm -f HyprVox.zip HyprVox.zip.sha256 CallScribe.zip CallScribe.zip.sha256
  ditto -c -k --keepParent HyprVox.app HyprVox.zip
  cp HyprVox.zip CallScribe.zip
  shasum -a 256 HyprVox.zip > HyprVox.zip.sha256
  shasum -a 256 CallScribe.zip > CallScribe.zip.sha256
)
echo "zipped $ROOT/dist/HyprVox.zip and $ROOT/dist/CallScribe.zip"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x CallScribe 2>/dev/null || true
  if [[ -d /Applications/CallScribe.app ]]; then
    osascript -e 'tell application "Finder" to delete (POSIX file "/Applications/CallScribe.app" as alias)' >/dev/null
  fi
  rm -rf /Applications/HyprVox.app
  cp -R "$APP" /Applications/HyprVox.app
  echo "installed /Applications/HyprVox.app"
fi
