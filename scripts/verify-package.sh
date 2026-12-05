#!/bin/bash
set -euo pipefail
if [[ $# -lt 2 || $# -gt 3 || ($# -eq 3 && "$3" != "--signed") ]]; then
    echo "Usage: verify-package.sh package-path app-path [--signed]" >&2
    exit 1
fi
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$ROOT_DIR/.build"
WORK_DIR="$(mktemp -d "$ROOT_DIR/.build/package-check.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
pkgutil --expand-full "$1" "$WORK_DIR/expanded"
python3 "$ROOT_DIR/scripts/packaging_checks.py" package "$WORK_DIR/expanded" "$2"
if [[ "${3:-}" == "--signed" ]]; then
    APP="$WORK_DIR/expanded/Payload/Applications/Retroamp.app"
    codesign --verify --deep --strict \
        -R 'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$APP"
    xcrun stapler validate "$APP"
    spctl --assess --type execute "$APP"
fi
