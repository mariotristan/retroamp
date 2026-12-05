#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/.build/Retroamp.app"
UNIVERSAL=false
if [[ "${1:-}" == "--universal" ]]; then
    UNIVERSAL=true
    shift
fi
if [[ $# -ne 0 && $# -ne 2 ]]; then
    echo "Usage: build-macos-app.sh [--universal] [version build-number]" >&2
    exit 1
fi
VERSION="${1:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")}"
BUILD_NUMBER="${2:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ROOT_DIR/Resources/Info.plist")}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo "Version must have three numeric components; build number must be a positive integer." >&2
    exit 1
fi

BINARIES=()
if "$UNIVERSAL"; then
    for arch in arm64 x86_64; do
        BUILD_DIR="$ROOT_DIR/.build/universal-$arch"
        swift build --package-path "$ROOT_DIR" --scratch-path "$BUILD_DIR" -c release --arch "$arch"
        BIN_DIR="$(swift build --package-path "$ROOT_DIR" --scratch-path "$BUILD_DIR" -c release --arch "$arch" --show-bin-path)"
        BINARIES+=("$BIN_DIR/Retroamp")
    done
else
    swift build --package-path "$ROOT_DIR" -c release
    BIN_DIR="$(swift build --package-path "$ROOT_DIR" -c release --show-bin-path)"
    BINARIES+=("$BIN_DIR/Retroamp")
fi

# Reassemble this specific generated bundle so stale signatures/resources cannot enter a package.
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
if "$UNIVERSAL"; then
    lipo -create "${BINARIES[@]}" -output "$APP_DIR/Contents/MacOS/Retroamp"
    lipo "$APP_DIR/Contents/MacOS/Retroamp" -verify_arch arm64 x86_64
else
    cp "${BINARIES[0]}" "$APP_DIR/Contents/MacOS/Retroamp"
fi
chmod 755 "$APP_DIR/Contents/MacOS/Retroamp"
cp "$ROOT_DIR/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP_DIR/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_DIR/Contents/Info.plist"
python3 "$ROOT_DIR/scripts/packaging_checks.py" app "$APP_DIR"
printf 'Built %s\n' "$APP_DIR"
