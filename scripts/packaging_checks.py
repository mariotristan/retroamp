#!/usr/bin/env python3
"""Validate bundle/payload contracts without installing or launching anything."""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import xml.etree.ElementTree as ET


def require(condition, message):
    if not condition:
        raise ValueError(message)


def manifest(directory):
    require(directory.is_dir() and not directory.is_symlink(), "Artifact directory is missing or is a symlink")
    files = {}
    for path in directory.rglob("*"):
        require(not path.is_symlink(), "Unexpected symlink in artifact")
        if path.is_file():
            files[str(path.relative_to(directory))] = hashlib.sha256(path.read_bytes()).hexdigest()
    return files


def check_app(app):
    require(app.is_dir() and not app.is_symlink(), "App must be a real directory")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    require(info.get("CFBundleIdentifier") == "com.retroamp.app", "Unexpected bundle identifier")
    require(info.get("CFBundleExecutable") == "Retroamp", "Unexpected bundle executable")
    require(info.get("CFBundlePackageType") == "APPL", "Bundle is not an application")
    require(info.get("LSMinimumSystemVersion") == "13.0", "Unexpected minimum macOS version")
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", str(info.get("CFBundleShortVersionString", ""))),
            "Invalid marketing version")
    require(re.fullmatch(r"[1-9][0-9]*", str(info.get("CFBundleVersion", ""))), "Invalid build number")
    for key in ("NSAppleEventsUsageDescription", "NSAudioCaptureUsageDescription"):
        require(isinstance(info.get(key), str) and info[key].strip(), f"Missing {key}")
    binary = app / "Contents/MacOS/Retroamp"
    require(binary.is_file() and binary.stat().st_mode & 0o111, "Missing executable or execute permission")
    require(info.get("CFBundleIconFile") == "AppIcon", "Unexpected icon reference")
    require((app / "Contents/Resources/AppIcon.icns").is_file(), "Missing app icon")
    manifest(app)
    return info


def check_package(expanded, app):
    info = check_app(app)
    package = ET.parse(expanded / "PackageInfo").getroot()
    require(package.get("identifier") == "com.retroamp.app.pkg", "Unexpected package identifier")
    require(package.get("version") == info["CFBundleShortVersionString"], "Package/app version mismatch")
    require(package.get("install-location") == "/", "Unexpected install location")
    require(package.find("scripts") is None, "Installer scripts are not permitted")
    relocate = package.find("relocate")
    require(package.get("relocatable") == "false" and (relocate is None or len(relocate) == 0),
            "Application relocation is not permitted")
    bundles = package.findall("bundle")
    require(len(bundles) == 1 and bundles[0].get("path") == "./Applications/Retroamp.app"
            and bundles[0].get("id") == info["CFBundleIdentifier"]
            and bundles[0].get("CFBundleVersion") == info["CFBundleVersion"],
            "Package bundle location, identifier or build number differs from the app")
    strict = package.find("strict-identifier/bundle")
    versioned = package.find("bundle-version/bundle")
    require(strict is not None and strict.get("id") == info["CFBundleIdentifier"],
            "Strict bundle identification is required")
    require(versioned is not None and versioned.get("id") == info["CFBundleIdentifier"],
            "Bundle version checking is required")
    payload = manifest(expanded / "Payload")
    expected = {f"Applications/Retroamp.app/{name}": digest for name, digest in manifest(app).items()}
    require(payload == expected, "Package payload differs from the app or includes unexpected files")
    require((expanded / "Payload/Applications/Retroamp.app/Contents/MacOS/Retroamp").stat().st_mode & 0o111,
            "Packaged executable lost execute permission")


def check_signature(metadata, entitlements, team):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Invalid Apple team ID")
    require(f"TeamIdentifier={team}" in metadata.splitlines(), "Signing team mismatch")
    flags = re.search(r"flags=(0x[0-9a-fA-F]+)", metadata)
    require(flags and int(flags[1], 16) & 0x10000, "Hardened Runtime is not enabled")
    expected = {"com.apple.security.automation.apple-events": True,
                "com.apple.security.device.audio-input": True}
    require(entitlements == expected, "Unexpected or missing entitlements, including debug allowances")


def check_notarization(result):
    require(result.get("status") == "Accepted" and isinstance(result.get("id"), str) and result["id"],
            "Apple notarization did not return Accepted; no distribution artifact may be uploaded")


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    app = commands.add_parser("app")
    app.add_argument("path", type=Path)
    package = commands.add_parser("package")
    package.add_argument("expanded", type=Path)
    package.add_argument("app", type=Path)
    signature = commands.add_parser("signature")
    signature.add_argument("metadata", type=Path)
    signature.add_argument("entitlements", type=Path)
    signature.add_argument("team")
    notary = commands.add_parser("notarization")
    notary.add_argument("response", type=Path)
    args = parser.parse_args()
    try:
        if args.command == "app":
            check_app(args.path)
        elif args.command == "package":
            check_package(args.expanded, args.app)
        elif args.command == "signature":
            check_signature(args.metadata.read_text(), plistlib.loads(args.entitlements.read_bytes()), args.team)
        else:
            check_notarization(json.loads(args.response.read_text()))
    except (OSError, ValueError, ET.ParseError, plistlib.InvalidFileException) as error:
        parser.exit(1, f"Artifact verification failed: {error}\n")


if __name__ == "__main__":
    main()
