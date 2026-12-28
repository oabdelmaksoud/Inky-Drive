#!/usr/bin/env python3
"""Check that generic IPA packaging leaves device setup private and untouched."""
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
import zipfile


class PackagingTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.app = Path(directory.name) / "CellUseDemo.app"
        self.app.mkdir()
        (self.app / "CellUseDemo").write_bytes(b"fixture")
        self.output = self.app.parent / "generic.ipa"

    def package(self, *options):
        return subprocess.run(
            [sys.executable, Path(__file__).with_name("package-unsigned.py"),
             "--app", self.app, "--output", self.output, *options],
            capture_output=True, text=True)

    def test_omit_only_top_level_cellular(self):
        shortcut = self.app / "cellular" / "example" / "setup.shortcut"
        shortcut.parent.mkdir(parents=True)
        shortcut.write_bytes(b"personal")
        nested = self.app / "resources" / "cellular" / "guide.txt"
        nested.parent.mkdir(parents=True)
        nested.write_text("keep")
        self.assertNotEqual(self.package().returncode, 0)
        self.assertFalse(self.output.exists())
        result = self.package("--omit-cellular")
        self.assertEqual(result.returncode, 0, result.stderr)
        with zipfile.ZipFile(self.output) as ipa:
            self.assertEqual(ipa.namelist(), ["Payload/CellUseDemo.app/CellUseDemo",
                                              "Payload/CellUseDemo.app/resources/cellular/guide.txt"])
        self.assertEqual(shortcut.read_bytes(), b"personal")

    def test_reject_private_material_even_when_omitting_cellular(self):
        for name in ["other.shortcut", "embedded.mobileprovision", "_CodeSignature", "linked"]:
            with self.subTest(name=name):
                path = self.app / name
                if name == "linked":
                    path.symlink_to("CellUseDemo")
                elif name == "_CodeSignature":
                    path.mkdir()
                else:
                    path.touch()
                result = self.package("--omit-cellular")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(name, result.stderr)
                self.assertFalse(self.output.exists())
                if path.is_dir():
                    path.rmdir()
                else:
                    path.unlink()


if __name__ == "__main__":
    unittest.main()
