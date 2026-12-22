#!/usr/bin/env bash
# Downloads the transcribe.cpp xcframework (MIT) into Vendor/ and checks its sha256.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="v0.6.0"
SHA256="f28118bb9223a5165319fff039af5ba0c8d645b55840ea9644c7d9ca88363ccd"
ZIP="Vendor/TranscribeCpp.xcframework.zip"
if [[ -d Vendor/TranscribeCpp.xcframework ]]; then exit 0; fi
mkdir -p Vendor
curl -fsSL -o "$ZIP" "https://github.com/handy-computer/transcribe.cpp/releases/download/$VERSION/TranscribeCpp.xcframework.zip"
echo "$SHA256  $ZIP" | shasum -a 256 -c -
unzip -q "$ZIP" -d Vendor
rm "$ZIP"
