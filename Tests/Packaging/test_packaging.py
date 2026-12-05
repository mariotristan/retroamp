import importlib.util
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("packaging_checks", ROOT / "scripts/packaging_checks.py")
checks = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(checks)


class PackagingTests(unittest.TestCase):
    def setUp(self):
        self.work = tempfile.TemporaryDirectory(prefix="retroamp-packaging-test-")
        self.addCleanup(self.work.cleanup)
        self.app = Path(self.work.name) / "Retroamp.app"
        (self.app / "Contents/MacOS").mkdir(parents=True)
        (self.app / "Contents/Resources").mkdir()
        shutil.copyfile(ROOT / "Resources/Info.plist", self.app / "Contents/Info.plist")
        (self.app / "Contents/Resources/AppIcon.icns").write_bytes(b"fixture icon")
        binary = self.app / "Contents/MacOS/Retroamp"
        binary.write_bytes(b"fixture executable")
        binary.chmod(0o755)
        self.expanded = Path(self.work.name) / "expanded"
        (self.expanded / "Payload/Applications").mkdir(parents=True)
        self.package = ET.Element("pkg-info", {
            "identifier": "com.retroamp.app.pkg", "version": "0.1.0", "install-location": "/",
            "relocatable": "false"
        })
        ET.SubElement(self.package, "bundle", {
            "path": "./Applications/Retroamp.app", "id": "com.retroamp.app", "CFBundleVersion": "1"
        })
        for tag in ("strict-identifier", "bundle-version"):
            ET.SubElement(ET.SubElement(self.package, tag), "bundle", {"id": "com.retroamp.app"})
        self.write_package()
        shutil.copytree(self.app, self.expanded / "Payload/Applications/Retroamp.app")

    def write_package(self):
        ET.ElementTree(self.package).write(self.expanded / "PackageInfo")

    def update_info(self, key, value):
        path = self.app / "Contents/Info.plist"
        info = plistlib.loads(path.read_bytes())
        info[key] = value
        path.write_bytes(plistlib.dumps(info))

    def test_exact_app_and_payload_pass_without_installing(self):
        checks.check_app(self.app)
        checks.check_package(self.expanded, self.app)

    def test_missing_permissions_or_wrong_bundle_identifier_fail(self):
        for key, value in [("NSAudioCaptureUsageDescription", ""),
                           ("NSAppleEventsUsageDescription", ""),
                           ("CFBundleIdentifier", "unexpected.app")]:
            with self.subTest(key=key):
                shutil.copyfile(ROOT / "Resources/Info.plist", self.app / "Contents/Info.plist")
                self.update_info(key, value)
                with self.assertRaises(ValueError):
                    checks.check_app(self.app)

    def test_extra_payload_and_changed_executable_are_rejected(self):
        payload = self.expanded / "Payload"
        extra = payload / "unexpected-file"
        extra.write_text("not part of Retroamp")
        with self.assertRaises(ValueError):
            checks.check_package(self.expanded, self.app)
        extra.unlink()
        (payload / "Applications/Retroamp.app/Contents/MacOS/Retroamp").write_bytes(b"changed")
        with self.assertRaises(ValueError):
            checks.check_package(self.expanded, self.app)

    def test_symlink_payload_is_rejected(self):
        (self.expanded / "Payload/unexpected-link").symlink_to(self.app)
        with self.assertRaises(ValueError):
            checks.check_package(self.expanded, self.app)

    def test_install_location_relocation_scripts_and_version_mismatch_fail(self):
        for attribute, value in [("install-location", "/tmp"), ("version", "9.9.9"), ("relocatable", "true")]:
            original = self.package.get(attribute)
            self.package.set(attribute, value)
            self.write_package()
            with self.assertRaises(ValueError):
                checks.check_package(self.expanded, self.app)
            self.package.set(attribute, original)
        for tag in ("scripts", "relocate"):
            node = ET.SubElement(self.package, tag)
            if tag == "relocate":
                ET.SubElement(node, "bundle", {"id": "com.retroamp.app"})
            self.write_package()
            with self.assertRaises(ValueError):
                checks.check_package(self.expanded, self.app)
            self.package.remove(node)

    def test_empty_relocation_container_is_valid_but_build_and_strict_identity_must_match(self):
        ET.SubElement(self.package, "relocate")
        self.write_package()
        checks.check_package(self.expanded, self.app)
        self.package.find("bundle").set("CFBundleVersion", "99")
        self.write_package()
        with self.assertRaises(ValueError):
            checks.check_package(self.expanded, self.app)
        self.package.find("bundle").set("CFBundleVersion", "1")
        self.package.remove(self.package.find("strict-identifier"))
        self.write_package()
        with self.assertRaises(ValueError):
            checks.check_package(self.expanded, self.app)

    def test_signature_requires_runtime_correct_team_and_only_required_entitlements(self):
        entitlements = plistlib.loads((ROOT / "Resources/Retroamp.entitlements").read_bytes())
        metadata = "flags=0x10000(runtime)\nTeamIdentifier=ABCDEFGHIJ"
        checks.check_signature(metadata, entitlements, "ABCDEFGHIJ")
        for text in [metadata.replace("0x10000", "0x0"),
                     metadata.replace("ABCDEFGHIJ", "ZYXWVUTSRQ")]:
            with self.assertRaises(ValueError):
                checks.check_signature(text, entitlements, "ABCDEFGHIJ")
        for key in ("com.apple.security.get-task-allow", "com.apple.security.cs.disable-library-validation"):
            with self.assertRaises(ValueError):
                checks.check_signature(metadata, {**entitlements, key: True}, "ABCDEFGHIJ")

    @unittest.skipUnless(sys.platform == "darwin", "codesign fixture requires macOS Command Line Tools")
    def test_actual_adhoc_fixture_emits_runtime_flag_and_xml_entitlements(self):
        source = Path(self.work.name) / "fixture.c"
        source.write_text("int main(void) { return 0; }\n")
        subprocess.run(["clang", str(source), "-o", str(self.app / "Contents/MacOS/Retroamp")],
                       check=True, capture_output=True)
        subprocess.run(["codesign", "--force", "--sign", "-", "--options", "runtime",
                        "--entitlements", str(ROOT / "Resources/Retroamp.entitlements"), str(self.app)],
                       check=True, capture_output=True)
        subprocess.run(["codesign", "--verify", "--deep", "--strict", str(self.app)],
                       check=True, capture_output=True)
        entitlements = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(self.app)],
                                     check=True, capture_output=True).stdout
        self.assertEqual(plistlib.loads(entitlements),
                         plistlib.loads((ROOT / "Resources/Retroamp.entitlements").read_bytes()))
        metadata = subprocess.run(["codesign", "-d", "--verbose=4", str(self.app)],
                                  check=True, capture_output=True, text=True).stderr
        self.assertTrue(int(re.search(r"flags=(0x[0-9a-fA-F]+)", metadata)[1], 16) & 0x10000)

    def test_only_accepted_notarization_can_proceed(self):
        checks.check_notarization({"status": "Accepted", "id": "submission-id"})
        for result in ({}, {"status": "Accepted"}, {"status": "Invalid", "id": "submission-id"},
                       {"status": "In Progress", "id": "submission-id"}):
            with self.assertRaises(ValueError):
                checks.check_notarization(result)

    def test_scripts_reject_missing_credentials_and_invalid_version_before_building(self):
        environment = {"PATH": os.environ["PATH"]}
        for script, args in [
            ("distribute-macos.sh", []),
            ("package-macos.sh", []),
            ("build-macos-app.sh", ["0.2.0;unexpected", "2"]),
            ("build-macos-app.sh", ["0.2.0", "0"]),
        ]:
            with self.subTest(script=script, args=args):
                result = subprocess.run(["bash", str(ROOT / "scripts" / script), *args],
                                        env=environment, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(result.stderr.strip())


if __name__ == "__main__":
    unittest.main()
