#!/bin/bash
# Only update an unchanged installation managed by this script.
set -euo pipefail
dir=${1:?Missing bin directory}
[[ "$dir" = /* ]] || { echo 'BINDIR must be an absolute path.' >&2; exit 2; }
mkdir -p "$dir"
target="$dir/mcclean"
receipt="$dir/.mcclean.sha256"
stage=$(mktemp -d "$dir/.mcclean-install.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
install -m 755 target/release/mcclean "$stage/mcclean"
digest() { shasum -a 256 < "$1" | cut -d' ' -f1; }
digest "$stage/mcclean" > "$stage/receipt"
if [[ -L "$target" || -L "$receipt" || ( -e "$receipt" && ! -f "$receipt" ) ]]; then
  echo 'Refusing to replace a symlink or special file.' >&2
  exit 1
fi
if [[ -e "$target" ]]; then
  if [[ ! -f "$target" || ! -f "$receipt" || "$(digest "$target")" != "$(cat "$receipt")" ]]; then
    echo "Existing file is not a managed installation. Choose a different BINDIR: $target" >&2
    exit 1
  fi
  mv -f "$stage/mcclean" "$target"
else
  ln "$stage/mcclean" "$target"
fi
mv -f "$stage/receipt" "$receipt"
"$target" --version
echo "Installed $target"
case ":${PATH}:" in
  *":$dir:"*) ;;
  *) echo "Add $dir to your PATH or use the absolute path." ;;
esac
