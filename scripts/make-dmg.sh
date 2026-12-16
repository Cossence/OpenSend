#!/bin/bash
# Packs build/OpenSend.app into a DMG with a checksum. Run build-app.sh first.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-0.1.0}"
APP="$ROOT/build/OpenSend.app"
DMG="$ROOT/build/OpenSend-$VERSION.dmg"
[[ -d "$APP" ]] || { echo "Run scripts/build-app.sh first."; exit 1; }
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname OpenSend -srcfolder "$STAGE" -format UDZO -ov "$DMG"
(cd "$ROOT/build" && shasum -a 256 "OpenSend-$VERSION.dmg" > "OpenSend-$VERSION.dmg.sha256")
echo "Built $DMG"
