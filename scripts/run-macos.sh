#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/.build/Retroamp.app"
CONTENTS_DIR="$APP_DIR/Contents"

swift build --package-path "$ROOT_DIR" -c release
mkdir -p "$CONTENTS_DIR/MacOS" "$CONTENTS_DIR/Resources"
cp "$ROOT_DIR/.build/release/Retroamp" "$CONTENTS_DIR/MacOS/Retroamp"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$CONTENTS_DIR/Resources/AppIcon.icns"
open "$APP_DIR"

printf 'Launched %s\n' "$APP_DIR"
