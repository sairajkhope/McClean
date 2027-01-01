#!/bin/bash
set -euo pipefail

# Local and public archives share the same payload and extracted-file tests.
# Only release-cli.sh requests Developer ID signing and talks to Apple.
cli_version() {
  local version
  version=$(plutil -extract CFBundleShortVersionString raw ui/Info.plist) || return 1
  [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  grep -Fxq "version = \"$version\"" Cargo.toml || return 1
  printf '%s\n' "$version"
}

stage_cli() {
  local bundle=$1 identity=$2 cli="$1/mcclean" guide
  mkdir -p "$bundle"/{scripts,docs,examples,completions}
  install -m 755 target/release/mcclean "$cli"
  [[ "$(/usr/bin/lipo -archs "$cli")" == "$(uname -m)" ]] || {
    echo 'The CLI architecture does not match the build host.' >&2
    exit 1
  }
  if [[ "$identity" == - ]]; then
    codesign --force --sign - --timestamp=none "$cli"
    echo 'Local macOS 14+ build with an ad hoc signature.' >"$bundle/README.md"
  else
    codesign --force --sign "$identity" --identifier org.mcclean.cli \
      --options runtime --timestamp "$cli"
    echo 'Developer ID signed CLI for macOS 14+.' >"$bundle/README.md"
  fi
  cp LICENSE docs/YARA-LICENSE.txt "$bundle/"
  cp docs/cli.md docs/cli-*.md docs/terminal-cleanup.md docs/mcp.md \
    docs/protection.md docs/second-engine.md "$bundle/docs/"
  for guide in cli-smart cli-config cli-history cli-updates; do
    test -s "$bundle/docs/$guide.md" || { echo "Missing $guide guide." >&2; exit 1; }
  done
  cp scripts/mcclean_mcp.py "$bundle/scripts/"
  cp examples/agent_scan.py "$bundle/examples/"
  "$cli" completions bash >"$bundle/completions/mcclean.bash"
  "$cli" completions fish >"$bundle/completions/mcclean.fish"
  "$cli" completions zsh >"$bundle/completions/_mcclean"
  python3 scripts/notices.py >"$bundle/Rust-LICENSES.txt"
  cat >>"$bundle/README.md" <<'GUIDE'

# Lightning McClean CLI

Run `./mcclean --help` or `./mcclean schema --json` from this directory.
For a read-only agent example use `python3 examples/agent_scan.py . --cli ./mcclean`.
Only `./mcclean open` requests the separately installed desktop app. Review
[cleanup safeguards](docs/terminal-cleanup.md) before moving anything to Trash.

See the [CLI guide](docs/cli.md) and the optional [MCP server](docs/mcp.md).
The Python example and MCP server require Python 3. Shell completion files
for Bash, Zsh and Fish are in `completions/`. Keep all files from a trusted release.

The separate source checkout contains the desktop documentation and build
scripts. Building the scanner requires Xcode with Clang and libclang, stable
Rust with Cargo, Python 3 and Make.
GUIDE

  # Desktop-only references in shared Markdown are plain text in the CLI kit.
  python3 -I - "$bundle" <<'PY'
from pathlib import Path
import re, sys
root = Path(sys.argv[1]).resolve()

def link(match):
    label, href = match.groups()
    path = href.split("#", 1)[0]
    if not path or "://" in path or path.startswith("mailto:"):
        return match[0]
    target = (root / "docs" / path).resolve()
    return match[0] if root in target.parents and target.exists() else label

for guide in (root / "docs").glob("*.md"):
    text = re.sub(r"\[([^\]\n]*)\]\(([^)\n]+)\)", link, guide.read_text(encoding="utf-8"))
    guide.write_text(text, encoding="utf-8")
PY
}

verify_cli() {
  local bundle=$1 version=$2 cli="$1/mcclean" shell
  codesign --verify --strict --all-architectures "$cli"
  for shell in mcclean.bash _mcclean mcclean.fish; do
    test -s "$bundle/completions/$shell"
  done
  "$cli" schema --json | python3 -I -c '
import json, sys
report = json.load(sys.stdin)
commands = {c["name"]: c for c in report["commands"]}
assert report["ok"] and report["version"] == sys.argv[1]
assert report["schema_version"] == 1 and report["read_only"] is False
assert commands["clean"]["read_only"] is False
assert commands["search"]["read_only"] is True
assert "--all" in commands["smart"]["flags"] and "open" not in commands
' "$version"
  "$cli" search "$bundle" --query cli.md --limit 5 --json | python3 -I -c '
import json, sys
report = json.load(sys.stdin)
assert report["ok"] and report["matched"] == report["returned"] == 1
'
  python3 -I "$bundle/examples/agent_scan.py" "$bundle" --cli "$cli" >/dev/null
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  [[ $# == 0 ]] || { echo 'Usage: bash scripts/package-cli.sh' >&2; exit 2; }
  version=$(cli_version)
  base="mcclean-$version-$(uname -m)-local"
  mkdir -p build/dist
  work=$(mktemp -d "$PWD/build/cli.XXXXXXXX")
  trap 'rm -rf "$work"' EXIT
  stage_cli "$work/$base" -
  (
    cd "$work"
    mkdir check
    COPYFILE_DISABLE=1 tar -czf "$base.tar.gz" "$base"
    tar -xzf "$base.tar.gz" -C check
    verify_cli "$work/check/$base" "$version"
    shasum -a 256 "$base.tar.gz" > "$base.tar.gz.sha256"
  )
  mv "$work/$base.tar.gz" "$work/$base.tar.gz.sha256" build/dist/
  echo "Verified build/dist/$base.tar.gz"
fi
