#!/usr/bin/env bash
# Builds the app and packs it as build/Sawt-<version>.zip for a GitHub release.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' scripts/Info.plist)"
bash scripts/bundle.sh

APP="$ROOT/build/Sawt.app"
codesign --verify --deep --strict "$APP"

ZIP="$ROOT/build/Sawt-$VERSION.zip"
rm -f "$ZIP"
# ditto keeps the bundle's signature and extended attributes intact; zip does not.
ditto -c -k --keepParent "$APP" "$ZIP"
(cd build && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")
echo "Packed $ZIP"
cat "$ZIP.sha256"
