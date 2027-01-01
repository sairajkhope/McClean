#!/bin/bash
set -euo pipefail
root=$(mktemp -d "$PWD/build/install.XXXXXXXX")
trap 'rm -rf "$root"' EXIT
bin="$root/bin with spaces"
install_cli() { bash scripts/install-cli.sh "$bin"; }
install_cli
install_cli
"$bin/mcclean" schema --json | python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["headless"] and not r["read_only"] and all(c["name"]!="open" for c in r["commands"])'
mkdir -p "$root/example project/target"
touch "$root/example project/target/.rustc_info.json" "$root/example project/Cargo.toml"
echo 'test' > "$root/example project/target/data"
python3 examples/agent_scan.py --cli "$bin/mcclean" "$root" |
  python3 -c 'import json,sys; r=json.load(sys.stdin); assert r["matched"] == 1 and r["logical_bytes"] == 5'
echo 'unrelated' > "$bin/mcclean"
if install_cli 2>/dev/null; then exit 1; fi
grep -qx unrelated "$bin/mcclean"
mv "$bin/mcclean" "$root/other"
ln -s "$root/other" "$bin/mcclean"
if install_cli 2>/dev/null; then exit 1; fi
test -L "$bin/mcclean"
grep -qx unrelated "$root/other"
