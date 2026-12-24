#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

bash "$ROOT/scripts/build-core.sh"
swift build -c release --product Sawt

APP="$ROOT/build/Sawt.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$ROOT/.build/release/Sawt" "$APP/Contents/MacOS/Sawt"
cp "$ROOT/scripts/Info.plist" "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp "$ROOT/assets/brand/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The model that finishes the text. It isn't in the repository. Without it the
# app pastes what was heard.
if [[ -f "$ROOT/models/thinker.gguf" ]]; then
  cp "$ROOT/models/thinker.gguf" "$APP/Contents/Resources/thinker.gguf"
else
  echo "warning: no models/thinker.gguf; this build pastes text as it was heard" >&2
fi

# Ad-hoc signatures change on every build, and macOS then silently drops the
# Accessibility grant. Prefer a stable local identity when one exists.
if [[ -z "${CODESIGN_IDENTITY:-}" ]]; then
  for name in sawt-dev roto-dev; do
    if security find-identity -p codesigning 2>/dev/null | grep -q "\"$name\""; then
      CODESIGN_IDENTITY="$name"
      break
    fi
  done
fi
IDENTITY="${CODESIGN_IDENTITY:--}"
if [[ "$IDENTITY" == "-" ]]; then
  echo "warning: ad-hoc signing; Accessibility must be granted again after each build" >&2
fi
codesign -s "$IDENTITY" --force "$APP"
echo "Built $APP"
