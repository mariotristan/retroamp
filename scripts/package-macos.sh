#!/bin/bash
set -euo pipefail
if [[ $# -ne 1 || ("$1" != "--signed" && "$1" != "--unsigned") ]]; then
    echo "Usage: package-macos.sh --signed|--unsigned (unsigned is for local/CI checks only)" >&2
    exit 1
fi
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/.build/Retroamp.app"
python3 "$ROOT_DIR/scripts/packaging_checks.py" app "$APP_DIR"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")"
PACKAGE_FLAGS=(--ownership recommended)
SUFFIX="-unsigned"
if [[ "$1" == "--signed" ]]; then
    : "${DEVELOPER_ID_INSTALLER_IDENTITY:?Developer ID Installer identity is required}"
    : "${SIGNING_KEYCHAIN:?Temporary signing keychain is required}"
    if [[ "$DEVELOPER_ID_INSTALLER_IDENTITY" != "Developer ID Installer: "* ]]; then
        echo "Signing requires a Developer ID Installer certificate, not development/ad-hoc signing." >&2
        exit 1
    fi
    codesign --verify --deep --strict \
        -R 'anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$APP_DIR"
    PACKAGE_FLAGS+=(--sign "$DEVELOPER_ID_INSTALLER_IDENTITY" --keychain "$SIGNING_KEYCHAIN" --timestamp)
    SUFFIX=""
fi
mkdir -p "$ROOT_DIR/.build/distribution"
PACKAGE="$ROOT_DIR/.build/distribution/Retroamp-$VERSION-macos$SUFFIX.pkg"
WORK_DIR="$(mktemp -d "$ROOT_DIR/.build/package-build.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
mkdir -p "$WORK_DIR/root/Applications"
ditto "$APP_DIR" "$WORK_DIR/root/Applications/Retroamp.app"
pkgbuild --analyze --root "$WORK_DIR/root" "$WORK_DIR/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsRelocatable false' "$WORK_DIR/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleHasStrictIdentifier true' "$WORK_DIR/components.plist"
/usr/libexec/PlistBuddy -c 'Set :0:BundleIsVersionChecked true' "$WORK_DIR/components.plist"
if ! pkgbuild --root "$WORK_DIR/root" --component-plist "$WORK_DIR/components.plist" \
    --identifier com.retroamp.app.pkg --version "$VERSION" --install-location / \
    "${PACKAGE_FLAGS[@]}" "$PACKAGE" >"$WORK_DIR/pkgbuild.log" 2>&1; then
    echo "pkgbuild failed; no distribution artifact is approved. Signing diagnostics are not logged." >&2
    exit 1
fi
VERIFY_ARGS=("$PACKAGE" "$APP_DIR")
if [[ "$1" == "--signed" ]]; then
    VERIFY_ARGS+=(--signed)
fi
"$ROOT_DIR/scripts/verify-package.sh" "${VERIFY_ARGS[@]}"
printf 'Created %s\n' "$PACKAGE"
