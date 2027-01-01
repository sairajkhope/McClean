"""Check desktop tap generation against a disposable source archive, offline."""

import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GENERATOR = ROOT / "scripts/homebrew-desktop.py"
VERSION = plistlib.loads((ROOT / "ui/Info.plist").read_bytes())["CFBundleShortVersionString"]


class DesktopRecipe(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dist = Path(temp.name)
        self.root = f"Lightning-McClean-{VERSION}"
        self.archive = self.dist / f"{self.root}-source.zip"

    def fixture(self, changes=None):
        files = [
            "Cargo.toml", "Cargo.lock", ".cargo/config.toml", "Makefile", "LICENSE",
            "src/main.rs", "scripts/yara.sh", "scripts/sparkle.sh", "scripts/notices.py",
            "scripts/sign.sh", "scripts/Menu.swift", "scripts/Monitor.swift",
            "scripts/UpdateJob.swift", "vendor/sparkle-cli/LICENSE", "docs/YARA-LICENSE.txt",
            "ui/Info.plist", "ui/Main.swift", "ui/MenuInfo.plist",
        ]
        contents = {name: (ROOT / name).read_bytes() for name in files}
        contents.update(changes or {})
        with zipfile.ZipFile(self.archive, "w") as output:
            for name, data in contents.items():
                if data is not None:
                    output.writestr(self.root + "/" + name, data)
        sha = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        self.archive.with_suffix(".zip.sha256").write_text(f"{sha}  {self.archive.name}\n")
        return sha

    def recipe(self, *args, success=True):
        result = subprocess.run(
            [
                sys.executable, GENERATOR, "--repository", "Example/McClean",
                "--version", VERSION, "--dist", self.dist, *args,
            ],
            capture_output=True,
            text=True,
            timeout=10,
        )
        if not success:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            return result.stderr
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_formula(self):
        sha = self.fixture()
        recipe = self.recipe()
        self.assertIn(f"/releases/download/v{VERSION}/{self.archive.name}", recipe)
        self.assertIn(sha, recipe)
        self.assertEqual(recipe.count('sha256 "'), 3)
        for line in (
            "class MccleanDesktop < Formula",
            "depends_on xcode: :build",
            "depends_on macos: :sonoma",
            'depends_on "rust" => :build',
            "allow_network_access! :build",
            "preserve_rpath",
            'resource("yara-source").cached_download',
            'resource("sparkle").cached_download',
            'resource "sparkle"',
            'resource "yara-source"',
            'system "make", "all", "SWIFT_UI_FLAGS=-disable-sandbox"',
            'prefix.install "build/Lightning McClean.app"',
            '"/usr/bin/codesign", "--verify", "--deep", "--strict"',
        ):
            self.assertIn(line, recipe)
        self.assertNotIn("bin.install", recipe)
        self.assertNotIn('system "open"', recipe)
        if shutil.which("ruby"):
            subprocess.run(["ruby", "-c"], input=recipe, text=True, capture_output=True, check=True)
        if os.getenv("MCCLEAN_TEST_HOMEBREW") == "1":
            subprocess.run(
                [
                    "brew", "ruby", "-e",
                    'require "formulary"; f = Formulary.from_contents("mcclean-desktop", '
                    'Pathname.pwd/"mcclean-desktop.rb", STDIN.read); '
                    f'abort unless f.version.to_s == "{VERSION}" && f.preserve_rpath? && '
                    'f.resources.length == 2 && f.caveats.include?("Lightning McClean.app")',
                ],
                input=recipe,
                text=True,
                timeout=20,
                check=True,
                env=dict(
                    os.environ,
                    HOMEBREW_NO_AUTO_UPDATE="1",
                    HOMEBREW_NO_ANALYTICS="1",
                    HOMEBREW_NO_INSTALL_FROM_API="1",
                    HOMEBREW_DEVELOPER="1",
                ),
            )

    def test_archive_integrity(self):
        self.fixture()
        with self.archive.open("ab") as f:
            f.write(b"modified")
        self.assertIn("Invalid SHA-256", self.recipe(success=False))
        self.fixture({"scripts/sign.sh": None})
        self.assertIn("Missing scripts/sign.sh", self.recipe(success=False))
        self.fixture({"../nested": b"file"})
        self.assertIn("Unexpected archive layout", self.recipe(success=False))

    def test_inputs_versions_and_resource_pins(self):
        self.fixture()
        self.recipe("--repository", "Example/McClean\nunsafe", success=False)
        self.recipe("--version", "1.0.0-beta", success=False)
        self.fixture({"ui/Info.plist": plistlib.dumps({"CFBundleShortVersionString": "0.0.0"})})
        self.assertIn("version does not match", self.recipe(success=False))
        for pin in ["scripts/yara.sh", "scripts/sparkle.sh"]:
            self.fixture({pin: b"no pin"})
            self.assertIn("checksums", self.recipe(success=False))


if __name__ == "__main__":
    unittest.main()
