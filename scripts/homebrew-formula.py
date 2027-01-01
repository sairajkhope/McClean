"""Generate a private or public tap formula from reviewed release files, offline."""

import argparse
import hashlib
import re
import stat
import sys
import zipfile
from pathlib import Path

ARCHES = {"arm64": "on_arm", "x86_64": "on_intel"}
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"
REPOSITORY = (
    r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,37}[A-Za-z0-9])?/[A-Za-z0-9][A-Za-z0-9_.-]{0,99}"
)


def checked_archive(path, root_name, required):
    """Require the packaged digest, a single root and the files the recipe uses."""
    checksum = path.with_suffix(".zip.sha256").read_text(encoding="ascii").split()
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    if checksum != [digest.hexdigest(), path.name]:
        raise ValueError(f"Invalid SHA-256 receipt for {path.name}")
    with zipfile.ZipFile(path) as archive:
        files = set()
        for entry in archive.infolist():
            root, slash, relative = entry.filename.partition("/")
            if (
                root != root_name
                or not slash
                or relative.startswith("/")
                or ".." in relative.split("/")
                or stat.S_ISLNK(entry.external_attr >> 16)
                or relative in files
            ):
                raise ValueError(f"Unexpected archive layout in {path.name}")
            if not entry.is_dir() and entry.file_size:
                files.add(relative)
        missing = set(required) - files
        if missing:
            raise ValueError(f"Missing {', '.join(sorted(missing))} in {path.name}")
    return digest.hexdigest()


def source_recipe(path, base_url):
    required = [
        "Cargo.toml",
        "Cargo.lock",
        ".cargo/config.toml",
        "Makefile",
        "src/main.rs",
        "scripts/yara.sh",
        "scripts/notices.py",
        "scripts/mcclean_mcp.py",
        "docs/YARA-LICENSE.txt",
        "LICENSE",
    ]
    root = path.stem.removesuffix("-source")
    sha = checked_archive(path, root, required)
    # Stage the exact archive expected by the source build before invoking Make.
    # Never interpolate arbitrary shell fragments from an archive into Ruby.
    with zipfile.ZipFile(path) as archive:
        script = archive.read(f"{root}/scripts/yara.sh").decode()
    release = re.search(rf"^version=({VERSION})$", script, re.MULTILINE)
    pin = re.search(r'echo "([0-9a-f]{64})  \$archive"', script)
    if not release or not pin:
        raise ValueError("Review the YARA version and checksum in scripts/yara.sh")
    yara = release[1]
    return f'''  url "{base_url}/{path.name}"
  sha256 "{sha}"

  allow_network_access! :build

  depends_on "rust" => :build
  depends_on macos: :sonoma

  resource "yara-source" do
    url "https://github.com/VirusTotal/yara/archive/refs/tags/v{yara}.tar.gz"
    sha256 "{pin[1]}"
  end

  def install
    ENV.prepend_path "PATH", Formula["rust"].opt_bin
    # Use the selected Apple toolchain for bindgen, including CLT-only installations.
    clang = Pathname(Utils.safe_popen_read("/usr/bin/xcrun", "--find", "clang").strip)
    ENV["LIBCLANG_PATH"] = (clang.dirname.parent/"lib").to_s
    ENV["SDKROOT"] = Utils.safe_popen_read("/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path").strip
    (buildpath/"build/vendor").mkpath
    cp resource("yara-source").cached_download, buildpath/"build/vendor/yara-{yara}.tar.gz"
    system "make", "cli"
    bin.install "target/release/mcclean"
    generate_completions_from_executable(bin/"mcclean", "completions")
    doc.install "docs/YARA-LICENSE.txt"
    (doc/"Rust-LICENSES.txt").write Utils.safe_popen_read("/usr/bin/python3", "scripts/notices.py")'''


def binary_recipe(dist, base_url, version):
    required = [
        "mcclean",
        "scripts/mcclean_mcp.py",
        "LICENSE",
        "YARA-LICENSE.txt",
        "Rust-LICENSES.txt",
        "completions/mcclean.bash",
        "completions/_mcclean",
        "completions/mcclean.fish",
    ]
    assets = {}
    for arch in ARCHES:
        path = dist / f"mcclean-{version}-{arch}.zip"
        if path.exists():
            assets[arch] = (path.name, checked_archive(path, path.stem, required))
    if not assets:
        raise ValueError(
            "No public CLI release ZIPs found. Use --source for a source release."
        )
    lines = []
    for arch, (name, sha) in assets.items():
        if len(assets) == 1:
            lines.extend(
                [
                    f'  url "{base_url}/{name}"',
                    f'  sha256 "{sha}"',
                    "",
                    f"  depends_on arch: :{arch}",
                ]
            )
        else:
            lines.extend(
                [
                    f"  {ARCHES[arch]} do",
                    f'    url "{base_url}/{name}"',
                    f'    sha256 "{sha}"',
                    "  end",
                    "",
                ]
            )
    return (
        "\n".join(lines)
        + '''
  depends_on macos: :sonoma

  def install
    bin.install "mcclean"
    bash_completion.install "completions/mcclean.bash" => "mcclean"
    zsh_completion.install "completions/_mcclean"
    fish_completion.install "completions/mcclean.fish"
    doc.install "YARA-LICENSE.txt", "Rust-LICENSES.txt"'''
    )


def generate(repository, version, dist, source=False):
    if not re.fullmatch(REPOSITORY, repository) or repository.endswith(".git"):
        raise ValueError(
            "Use a GitHub owner/repository slug without a URL or .git suffix"
        )
    if not re.fullmatch(VERSION, version):
        raise ValueError("Expected a numeric version such as 0.7.0")
    homepage = f"https://github.com/{repository}"
    base_url = f"{homepage}/releases/download/v{version}"
    if source:
        recipe = source_recipe(
            dist / f"Lightning-McClean-{version}-source.zip", base_url
        )
    else:
        recipe = binary_recipe(dist, base_url, version)
    return f'''class Mcclean < Formula
  desc "Inspect storage and review cleanup candidates on macOS"
  homepage "{homepage}"
  version "{version}"
  license "MIT"

{recipe}
    pkgshare.install "scripts/mcclean_mcp.py"
  end

  test do
    assert_equal "mcclean #{{version}}", shell_output("#{{bin}}/mcclean --version").strip
    schema = JSON.parse(shell_output("#{{bin}}/mcclean schema --json"))
    assert_equal 1, schema.fetch("schema_version")
    assert_equal true, schema.fetch("headless")
    commands = schema.fetch("commands").to_h {{ |cmd| [cmd.fetch("name"), cmd] }}
    refute_includes commands, "open"
    assert_equal "dry-run", commands.fetch("clean").fetch("default")
    (testpath/"fixture.txt").write "test"
    data = JSON.parse(shell_output("#{{bin}}/mcclean search . --query fixture.txt --json"))
    assert_equal 1, data.fetch("matched")
    assert_path_exists bash_completion/"mcclean"
    assert_path_exists zsh_completion/"_mcclean"
    assert_path_exists fish_completion/"mcclean.fish"
    assert_path_exists pkgshare/"mcclean_mcp.py"
    assert_path_exists doc/"YARA-LICENSE.txt"
    assert_path_exists doc/"Rust-LICENSES.txt"
  end
end
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repository", required=True, help="GitHub owner/project hosting the release"
    )
    parser.add_argument(
        "--version", required=True, help="Numeric version of the vVERSION release"
    )
    parser.add_argument("--dist", type=Path, default=Path("build/dist"))
    parser.add_argument(
        "--source", action="store_true", help="Build from the source release ZIP"
    )
    args = parser.parse_args()
    try:
        print(generate(args.repository, args.version, args.dist, args.source), end="")
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        sys.exit(f"homebrew-formula: {error}")


if __name__ == "__main__":
    main()
