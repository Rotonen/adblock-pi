#!/usr/bin/env python3
import importlib.util
import io
import json
import sys
import tarfile
import tempfile
import unittest
import zipfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent.parent
sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("license_policy", ROOT / "license-policy.py")
policy = importlib.util.module_from_spec(spec)
spec.loader.exec_module(policy)


class LicensePolicyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        for directory in (
            "debian", "notices/usr/share/doc/example", "notices/usr/share/common-licenses",
            "go/modules/example.org/module/@v",
        ):
            (self.root / directory).mkdir(parents=True)
        (self.root / "debian/installed-packages.tsv").write_text("example\t1\texample-source\t1\n")
        (self.root / "notices/usr/share/doc/example/copyright").write_text("Debian terms")
        (self.root / "notices/usr/share/common-licenses/GPL-3").write_text("GPL terms")
        (self.root / "go/modules.tsv").write_text("example.org/module\tv1.0.0\th1:test\n")
        (self.root / "go/blocky-build-info.txt").write_text("/blocky: go1.23.1\n")
        with zipfile.ZipFile(self.root / "go/modules/example.org/module/@v/v1.0.0.zip", "w") as archive:
            archive.writestr("example.org/module@v1.0.0/LICENSE", "Go module terms")
            archive.writestr("example.org/module@v1.0.0/THIRD_PARTY_NOTICES.md", "Third-party terms")
            archive.writestr("example.org/module@v1.0.0/LICENSES/MIT", "Bundled terms")
            archive.writestr("example.org/module@v1.0.0/code.go", "// SPDX-License-Identifier: MIT\npackage example")
        with tarfile.open(self.root / "go/go1.23.1.src.tar.gz", "w:gz") as archive:
            for name, data in (
                ("go/LICENSE", b"Go toolchain terms"),
                ("go/src/vendor/example/LICENSE", b"Go vendored terms"),
            ):
                entry = tarfile.TarInfo(name)
                entry.size = len(data)
                archive.addfile(entry, io.BytesIO(data))

    def test_requires_explicit_approval_and_matching_evidence(self):
        current = policy.inventory(self.root)
        candidate = {"schema": 1, "approved": False, "evidence": current["evidence"]}
        with self.assertRaisesRegex(ValueError, "not been approved"):
            policy.check(candidate, current)
        candidate["approved"] = True
        policy.check(candidate, json.loads(json.dumps(current)))
        (self.root / "notices/usr/share/doc/example/copyright").write_text("Changed terms")
        with self.assertRaisesRegex(ValueError, "deb:example"):
            policy.check(candidate, policy.inventory(self.root))

    def test_version_change_without_notice_change_is_accepted(self):
        current = policy.inventory(self.root)
        approved = {"schema": 1, "approved": True, "evidence": current["evidence"]}
        (self.root / "debian/installed-packages.tsv").write_text("example\t2\texample-source\t2\n")
        policy.check(approved, policy.inventory(self.root))

    def test_new_component_and_changed_module_license_are_rejected(self):
        current = policy.inventory(self.root)
        approved = {"schema": 1, "approved": True, "evidence": current["evidence"]}
        changed = json.loads(json.dumps(current))
        changed["evidence"]["go:new"] = {"LICENSE": "new"}
        with self.assertRaisesRegex(ValueError, "go:new"):
            policy.check(approved, changed)
        with zipfile.ZipFile(self.root / "go/modules/example.org/module/@v/v1.0.0.zip", "w") as archive:
            archive.writestr("example.org/module@v1.0.0/LICENSE", "Changed Go terms")
        with self.assertRaisesRegex(ValueError, "go:example.org/module"):
            policy.check(approved, policy.inventory(self.root))

    def test_changed_source_license_header_is_rejected(self):
        current = policy.inventory(self.root)
        approved = {"schema": 1, "approved": True, "evidence": current["evidence"]}
        with zipfile.ZipFile(self.root / "go/modules/example.org/module/@v/v1.0.0.zip", "w") as archive:
            archive.writestr("example.org/module@v1.0.0/LICENSE", "Go module terms")
            archive.writestr("example.org/module@v1.0.0/THIRD_PARTY_NOTICES.md", "Third-party terms")
            archive.writestr("example.org/module@v1.0.0/LICENSES/MIT", "Bundled terms")
            archive.writestr(
                "example.org/module@v1.0.0/code.go", "// SPDX-License-Identifier: AGPL-3.0\npackage example"
            )
        with self.assertRaisesRegex(ValueError, "go:example.org/module"):
            policy.check(approved, policy.inventory(self.root))

    def test_missing_notices_fail_closed(self):
        (self.root / "notices/usr/share/doc/example/copyright").unlink()
        with self.assertRaisesRegex(ValueError, "missing copyright"):
            policy.inventory(self.root)
        (self.root / "notices/usr/share/doc/example/copyright").write_text("Debian terms")
        with zipfile.ZipFile(self.root / "go/modules/example.org/module/@v/v1.0.0.zip", "w") as archive:
            archive.writestr("example.org/module@v1.0.0/code.go", "package example")
        with self.assertRaisesRegex(ValueError, "missing root license"):
            policy.inventory(self.root)

    def test_changed_common_license_is_rejected(self):
        current = policy.inventory(self.root)
        approved = {"schema": 1, "approved": True, "evidence": current["evidence"]}
        (self.root / "notices/usr/share/common-licenses/GPL-3").write_text("Changed GPL terms")
        with self.assertRaisesRegex(ValueError, "notices:debian-common-licenses"):
            policy.check(approved, policy.inventory(self.root))

    def test_changed_vendored_toolchain_license_is_rejected(self):
        current = policy.inventory(self.root)
        approved = {"schema": 1, "approved": True, "evidence": current["evidence"]}
        with tarfile.open(self.root / "go/go1.23.1.src.tar.gz", "w:gz") as archive:
            for name, data in (
                ("go/LICENSE", b"Go toolchain terms"),
                ("go/src/vendor/example/LICENSE", b"Changed vendored terms"),
            ):
                entry = tarfile.TarInfo(name)
                entry.size = len(data)
                archive.addfile(entry, io.BytesIO(data))
        with self.assertRaisesRegex(ValueError, "go:stdlib"):
            policy.check(approved, policy.inventory(self.root))

    def test_notice_bundle_contains_module_and_toolchain_licenses(self):
        destination = self.root / "output-notices"
        policy.inventory(self.root, destination)
        self.assertEqual(
            (destination / "go-modules/example.org/module@v1.0.0/LICENSE").read_text(), "Go module terms"
        )
        self.assertEqual(
            (destination / "go-modules/example.org/module@v1.0.0/THIRD_PARTY_NOTICES.md").read_text(),
            "Third-party terms",
        )
        self.assertEqual(
            (destination / "go-modules/example.org/module@v1.0.0/LICENSES/MIT").read_text(), "Bundled terms"
        )
        self.assertEqual((destination / "go-toolchain/LICENSE").read_text(), "Go toolchain terms")
        self.assertEqual(
            (destination / "go-toolchain/src/vendor/example/LICENSE").read_text(), "Go vendored terms"
        )


if __name__ == "__main__":
    unittest.main()
