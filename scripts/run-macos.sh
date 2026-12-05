#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/.build/Retroamp.app"
"$ROOT_DIR/scripts/build-macos-app.sh"
open "$APP_DIR"

printf 'Launched %s\n' "$APP_DIR"
