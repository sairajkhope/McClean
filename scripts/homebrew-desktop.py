"""Print the desktop Homebrew formula for a verified McClean source release."""

import argparse
import plistlib
import re
import runpy
import sys
import zipfile
from pathlib import Path

cli = runpy.run_path(str(Path(__file__).with_name("homebrew-formula.py")))


def generate(repository, version, dist):
    if not re.fullmatch(cli["REPOSITORY"], repository) or repository.endswith(".git"):
        raise ValueError("Expected a GitHub owner/repository slug")
    if not re.fullmatch(cli["VERSION"], version):
        raise ValueError("Expected a numeric release version")
    root = f"Lightning-McClean-{version}"
    path = dist / f"{root}-source.zip"
    sha = cli["checked_archive"](
        path,
        root,
        [
            "Cargo.toml",
            "Cargo.lock",
            ".cargo/config.toml",
            "Makefile",
            "src/main.rs",
            "scripts/yara.sh",
            "scripts/sparkle.sh",
            "scripts/notices.py",
            "scripts/sign.sh",
            "scripts/Menu.swift",
            "scripts/Monitor.swift",
            "scripts/UpdateJob.swift",
            "vendor/sparkle-cli/LICENSE",
            "docs/YARA-LICENSE.txt",
            "ui/Info.plist",
            "ui/Main.swift",
            "ui/MenuInfo.plist",
            "LICENSE",
        ],
    )
    with zipfile.ZipFile(path) as archive:
        info = plistlib.loads(archive.read(f"{root}/ui/Info.plist"))
        if info.get("CFBundleShortVersionString") != version:
            raise ValueError("The desktop version does not match the release")
        yara = archive.read(f"{root}/scripts/yara.sh").decode()
        sparkle = archive.read(f"{root}/scripts/sparkle.sh").decode()
    # Collect only strictly typed values. Never splice shell code into a formula.
    yversion = re.search(rf"^version=({cli['VERSION']})$", yara, re.MULTILINE)
    sversion = re.search(
        rf"^archive=build/vendor/Sparkle-({cli['VERSION']})\.tar\.xz$", sparkle, re.MULTILINE
    )
    checksum = r'echo "([0-9a-f]{64})  \$archive"'
    ysha = re.search(checksum, yara)
    ssha = re.search(checksum, sparkle)
    if not all((yversion, sversion, ysha, ssha)):
        raise ValueError("Review the YARA and Sparkle versions and checksums")
    y, s = yversion[1], sversion[1]
    home = f"https://github.com/{repository}"
    return f'''class MccleanDesktop < Formula
  desc "Review storage, app updates and file protection on macOS"
  homepage "{home}"
  url "{home}/releases/download/v{version}/{path.name}"
  version "{version}"
  sha256 "{sha}"
  license "MIT"

  allow_network_access! :build

  depends_on "rust" => :build
  depends_on macos: :sonoma
  depends_on xcode: :build

  # Keep the signed Sparkle framework and the nested app bundles intact.
  preserve_rpath
  skip_clean "Lightning McClean.app"

  resource "yara-source" do
    url "https://github.com/VirusTotal/yara/archive/refs/tags/v{y}.tar.gz"
    sha256 "{ysha[1]}"
  end

  resource "sparkle" do
    url "https://github.com/sparkle-project/Sparkle/releases/download/{s}/Sparkle-{s}.tar.xz"
    sha256 "{ssha[1]}"
  end

  def install
    ENV.prepend_path "PATH", Formula["rust"].opt_bin
    vendor = buildpath/"build/vendor"
    vendor.mkpath
    cp resource("yara-source").cached_download, vendor/"yara-{y}.tar.gz"
    cp resource("sparkle").cached_download, vendor/"Sparkle-{s}.tar.xz"
    ENV["SDKROOT"] = Utils.safe_popen_read("/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path").strip
    clang = Pathname(Utils.safe_popen_read("/usr/bin/xcrun", "--find", "clang").strip)
    ENV["LIBCLANG_PATH"] = (clang.dirname.parent/"lib").to_s
    ENV["CLANG_MODULE_CACHE_PATH"] = (buildpath/"build/clang-cache").to_s
    ENV["SWIFT_MODULECACHE_PATH"] = (buildpath/"build/swift-cache").to_s
    # The formula is already sandboxed. Apple's SwiftUI macro helper cannot
    # start a nested sandbox here. Only the two SwiftUI compiler calls need this.
    system "make", "all", "SWIFT_UI_FLAGS=-disable-sandbox"
    prefix.install "build/Lightning McClean.app"
  end

  def caveats
    <<~EOS
      Open the locally built app with:
        open "#{{opt_prefix}}/Lightning McClean.app"
      Turn off login jobs in McClean and quit the app before upgrading.
      Re-enable them from the new version after the upgrade.
    EOS
  end

  test do
    app = prefix/"Lightning McClean.app"
    system "/usr/bin/codesign", "--verify", "--deep", "--strict", "--all-architectures", app
    assert_path_exists app/"Contents/Helpers/LightningMenu.app/Contents/MacOS/LightningMenu"
    assert_path_exists app/"Contents/Resources/Rust-LICENSES.txt"
    scanner = app/"Contents/MacOS/scanner"
    assert_equal "mcclean #{{version}}", Utils.safe_popen_read(scanner, "--version").strip
  end
end
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--dist", type=Path, default=Path("build/dist"))
    args = parser.parse_args()
    try:
        print(generate(args.repository, args.version, args.dist), end="")
    except (OSError, ValueError, plistlib.InvalidFileException, zipfile.BadZipFile) as error:
        sys.exit(f"homebrew-desktop: {error}")


if __name__ == "__main__":
    main()
