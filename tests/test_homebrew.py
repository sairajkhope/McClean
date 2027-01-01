"""Offline tap recipe tests. No taps are added and no formulae are installed."""

import hashlib
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

GENERATOR = Path(__file__).resolve().parents[1] / "scripts" / "homebrew-formula.py"
VERSION = "0.7.0"
CLI_FILES = (
    "mcclean",
    "scripts/mcclean_mcp.py",
    "completions/mcclean.bash",
    "completions/_mcclean",
    "completions/mcclean.fish",
    "LICENSE",
    "YARA-LICENSE.txt",
    "Rust-LICENSES.txt",
)


class TapRecipe(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dist = Path(temp.name)

    def fixture(self, arch, files=CLI_FILES):
        directory = f"mcclean-{VERSION}-{arch}"
        path = self.dist / (directory + ".zip")
        with zipfile.ZipFile(path, "w") as archive:
            for name in files:
                archive.writestr(f"{directory}/{name}", b"fixture")
        self.receipt(path)
        return path

    @staticmethod
    def receipt(path):
        sha = hashlib.sha256(path.read_bytes()).hexdigest()
        path.with_suffix(".zip.sha256").write_text(f"{sha}  {path.name}\n")

    def recipe(self, *args, success=True):
        result = subprocess.run(
            [
                sys.executable,
                GENERATOR,
                "--repository",
                "Offline/Fixture",
                "--version",
                VERSION,
                "--dist",
                self.dist,
                *args,
            ],
            check=False,
            capture_output=True,
            text=True,
            timeout=10,
        )
        if not success:
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, "")
            return result.stderr
        self.assertEqual(result.returncode, 0, result.stderr)
        if shutil.which("ruby"):
            subprocess.run(
                ["ruby", "-c"],
                input=result.stdout,
                text=True,
                stdout=subprocess.DEVNULL,
                check=True,
                timeout=10,
            )
        if os.getenv("MCCLEAN_TEST_HOMEBREW") == "1":
            # Load the recipe into Homebrew itself without downloading its URL.
            subprocess.run(
                [
                    "brew",
                    "ruby",
                    "-e",
                    (
                        'require "formulary"; f = Formulary.from_contents("mcclean", '
                        'Pathname.pwd/"mcclean.rb", STDIN.read); '
                        f'abort unless f.version.to_s == "{VERSION}" && f.stable.url.end_with?(".zip"); '
                        'abort unless f.requirements.any? { |req| req.name == "macos" }; '
                        'if f.stable.url.end_with?("-source.zip"); '
                        'abort unless f.deps.any? { |d| d.name == "rust" && d.build? }; '
                        'abort unless f.resources.map(&:name) == ["yara-source"]; end'
                    ),
                ],
                input=result.stdout,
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
        return result.stdout

    def test_binary_recipe_and_architecture_constraints(self):
        arm = self.fixture("arm64")
        first = self.recipe()
        self.assertIn("depends_on arch: :arm64", first)
        self.assertNotIn("x86_64", first)
        self.assertIn("depends_on macos: :sonoma", first)
        self.assertNotIn('system "make"', first)
        for name in CLI_FILES[1:5]:
            self.assertIn(name, first)
        intel = self.fixture("x86_64")
        both = self.recipe()
        self.assertNotIn("depends_on arch:", both)
        self.assertIn("on_arm do", both)
        self.assertIn("on_intel do", both)
        for path in (arm, intel):
            self.assertIn(f"/releases/download/v{VERSION}/{path.name}", both)
            self.assertIn(hashlib.sha256(path.read_bytes()).hexdigest(), both)
        arm.unlink()
        self.assertIn("depends_on arch: :x86_64", self.recipe())

    def test_source_recipe_stages_pinned_resource(self):
        root = f"Lightning-McClean-{VERSION}"
        path = self.dist / (root + "-source.zip")
        yara = (GENERATOR.parent / "yara.sh").read_bytes()
        with zipfile.ZipFile(path, "w") as archive:
            for entry in (
                "Cargo.toml",
                "Cargo.lock",
                ".cargo/config.toml",
                "Makefile",
                "src/main.rs",
                "scripts/mcclean_mcp.py",
                "scripts/notices.py",
                "docs/YARA-LICENSE.txt",
                "LICENSE",
            ):
                archive.writestr(root + "/" + entry, b"fixture")
            archive.writestr(root + "/scripts/yara.sh", yara)
        self.receipt(path)
        recipe = self.recipe("--source")
        self.assertIn(path.name, recipe)
        self.assertIn(hashlib.sha256(path.read_bytes()).hexdigest(), recipe)
        self.assertIn("depends_on macos: :sonoma", recipe)
        self.assertIn('depends_on "rust" => :build', recipe)
        self.assertIn('ENV["LIBCLANG_PATH"]', recipe)
        self.assertIn('ENV["SDKROOT"]', recipe)
        self.assertIn('allow_network_access! :build', recipe)
        self.assertIn('system "make", "cli"', recipe)
        self.assertIn('resource "yara-source"', recipe)
        self.assertIn('resource("yara-source").cached_download', recipe)
        self.assertIn("generate_completions_from_executable", recipe)
        self.assertIn("scripts/notices.py", recipe)
        self.assertIn('doc/"Rust-LICENSES.txt"', recipe)
        self.assertIn("schema --json", recipe)
        self.assertIn('schema.fetch("headless")', recipe)
        self.assertIn('commands.fetch("clean").fetch("default")', recipe)
        self.assertNotIn("make run", recipe)
        self.assertNotIn("depends_on arch:", recipe)
        with zipfile.ZipFile(path, "a") as archive:
            archive.writestr(root + "/extra", b"changed")
        self.assertIn("Invalid SHA-256", self.recipe("--source", success=False))

    def test_source_requires_bindgen_paths_and_notice_script(self):
        root = f"Lightning-McClean-{VERSION}"
        path = self.dist / (root + "-source.zip")
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr(root + "/Cargo.toml", b"fixture")
        self.receipt(path)
        error = self.recipe("--source", success=False)
        self.assertIn(".cargo/config.toml", error)
        self.assertIn("scripts/notices.py", error)

    def test_rejects_local_missing_or_tampered_artifacts(self):
        self.fixture("arm64-local")
        self.assertIn("No public CLI", self.recipe(success=False))
        path = self.fixture("arm64", CLI_FILES[:-1])
        self.assertIn("Missing Rust-LICENSES", self.recipe(success=False))
        path.write_bytes(b"changed")
        self.assertIn("Invalid SHA-256", self.recipe(success=False))
        self.fixture("arm64", CLI_FILES + ("../outside",))
        self.assertIn("Unexpected archive layout", self.recipe(success=False))

    def test_rejects_untrusted_ruby_inputs(self):
        self.fixture("arm64")
        for key, value in [
            ("--repository", "owner/unsafe#{value}"),
            ("--repository", "owner/Project.git"),
            ("--repository", 'owner/name"\nend'),
            ("--version", "v1.2.0/../"),
        ]:
            self.recipe(key, value, success=False)


if __name__ == "__main__":
    unittest.main()
