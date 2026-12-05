#!/bin/bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/.build/Retroamp.app"
: "${DEVELOPER_ID_APPLICATION_P12_BASE64:?Configure the GitHub environment application certificate secret}"
: "${DEVELOPER_ID_APPLICATION_PASSWORD:?Configure the application certificate password secret}"
: "${DEVELOPER_ID_APPLICATION_IDENTITY:?Configure the Developer ID Application identity secret}"
: "${DEVELOPER_ID_INSTALLER_P12_BASE64:?Configure the GitHub environment installer certificate secret}"
: "${DEVELOPER_ID_INSTALLER_PASSWORD:?Configure the installer certificate password secret}"
: "${DEVELOPER_ID_INSTALLER_IDENTITY:?Configure the Developer ID Installer identity secret}"
: "${APPLE_NOTARY_KEY_P8:?Configure the notarization API private key secret}"
: "${APPLE_NOTARY_KEY_ID:?Configure the notarization API key ID secret}"
: "${APPLE_NOTARY_ISSUER_ID:?Configure the notarization API issuer ID secret}"
: "${APPLE_TEAM_ID:?Configure the APPLE_TEAM_ID GitHub environment variable}"
if [[ ! "$APPLE_TEAM_ID" =~ ^[A-Z0-9]{10}$ ||
      "$DEVELOPER_ID_APPLICATION_IDENTITY" != "Developer ID Application: "*" ($APPLE_TEAM_ID)" ||
      "$DEVELOPER_ID_INSTALLER_IDENTITY" != "Developer ID Installer: "*" ($APPLE_TEAM_ID)" ]]; then
    echo "Both Developer ID identities must belong to the configured Apple team." >&2
    exit 1
fi
python3 "$ROOT_DIR/scripts/packaging_checks.py" app "$APP_DIR"
lipo "$APP_DIR/Contents/MacOS/Retroamp" -verify_arch arm64 x86_64

umask 077
WORK_DIR="$(mktemp -d "${RUNNER_TEMP:-$ROOT_DIR/.build}/retroamp-signing.XXXXXX")"
export SIGNING_KEYCHAIN="$WORK_DIR/signing.keychain-db"
cleanup() {
    status=$?
    trap - EXIT
    if [[ -f "$SIGNING_KEYCHAIN" ]]; then
        if ! security delete-keychain "$SIGNING_KEYCHAIN" >/dev/null 2>&1; then
            echo "Failed to delete the temporary signing keychain." >&2
            status=1
        fi
    fi
    rm -rf "$WORK_DIR"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
KEYCHAIN_PASSWORD="$(openssl rand -base64 32)"
printf '%s' "$DEVELOPER_ID_APPLICATION_P12_BASE64" | base64 -D >"$WORK_DIR/application.p12"
printf '%s' "$DEVELOPER_ID_INSTALLER_P12_BASE64" | base64 -D >"$WORK_DIR/installer.p12"
printf '%s' "$APPLE_NOTARY_KEY_P8" >"$WORK_DIR/notary.p8"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN"
security set-keychain-settings -lut 5400 "$SIGNING_KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN"
security import "$WORK_DIR/application.p12" -k "$SIGNING_KEYCHAIN" \
    -P "$DEVELOPER_ID_APPLICATION_PASSWORD" -T /usr/bin/codesign >/dev/null
security import "$WORK_DIR/installer.p12" -k "$SIGNING_KEYCHAIN" \
    -P "$DEVELOPER_ID_INSTALLER_PASSWORD" -T /usr/bin/pkgbuild >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
    -k "$KEYCHAIN_PASSWORD" "$SIGNING_KEYCHAIN" >/dev/null
xcrun notarytool store-credentials RetroampNotary --key "$WORK_DIR/notary.p8" \
    --key-id "$APPLE_NOTARY_KEY_ID" --issuer "$APPLE_NOTARY_ISSUER_ID" \
    --keychain "$SIGNING_KEYCHAIN" >/dev/null

xattr -cr "$APP_DIR"
codesign --force --sign "$DEVELOPER_ID_APPLICATION_IDENTITY" --keychain "$SIGNING_KEYCHAIN" \
    --options runtime --timestamp --entitlements "$ROOT_DIR/Resources/Retroamp.entitlements" "$APP_DIR"
codesign --verify --deep --strict \
    -R "anchor apple generic and certificate leaf[subject.OU] = \"$APPLE_TEAM_ID\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists" "$APP_DIR"
codesign -d --verbose=4 "$APP_DIR" 2>"$WORK_DIR/signature.txt"
codesign -d --entitlements - --xml "$APP_DIR" >"$WORK_DIR/entitlements.plist" 2>/dev/null
python3 "$ROOT_DIR/scripts/packaging_checks.py" signature \
    "$WORK_DIR/signature.txt" "$WORK_DIR/entitlements.plist" "$APPLE_TEAM_ID"

ditto -c -k --keepParent "$APP_DIR" "$WORK_DIR/Retroamp.zip"
xcrun notarytool submit "$WORK_DIR/Retroamp.zip" --keychain-profile RetroampNotary \
    --keychain "$SIGNING_KEYCHAIN" --wait --timeout 30m --output-format json >"$WORK_DIR/app-notarization.json"
python3 "$ROOT_DIR/scripts/packaging_checks.py" notarization "$WORK_DIR/app-notarization.json"
xcrun stapler staple "$APP_DIR"
xcrun stapler validate "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
spctl --assess --type execute "$APP_DIR"

"$ROOT_DIR/scripts/package-macos.sh" --signed
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_DIR/Contents/Info.plist")"
PACKAGE="$ROOT_DIR/.build/distribution/Retroamp-$VERSION-macos.pkg"
xcrun notarytool submit "$PACKAGE" --keychain-profile RetroampNotary \
    --keychain "$SIGNING_KEYCHAIN" --wait --timeout 30m --output-format json >"$WORK_DIR/pkg-notarization.json"
python3 "$ROOT_DIR/scripts/packaging_checks.py" notarization "$WORK_DIR/pkg-notarization.json"
xcrun stapler staple "$PACKAGE"
xcrun stapler validate "$PACKAGE"
pkgutil --check-signature "$PACKAGE" >"$WORK_DIR/pkg-signature.txt"
grep -Fq "$DEVELOPER_ID_INSTALLER_IDENTITY" "$WORK_DIR/pkg-signature.txt"
spctl --assess --type install "$PACKAGE"
"$ROOT_DIR/scripts/verify-package.sh" "$PACKAGE" "$APP_DIR" --signed
(cd "$(dirname "$PACKAGE")" && shasum -a 256 "$(basename "$PACKAGE")" >"$(basename "$PACKAGE").sha256")
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'package=%s\nchecksum=%s.sha256\n' "$PACKAGE" "$PACKAGE" >>"$GITHUB_OUTPUT"
fi
printf 'Verified signed, notarized and stapled package: %s\n' "$PACKAGE"
