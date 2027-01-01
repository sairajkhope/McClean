#!/bin/bash
# Explicit distribution path. Sign a staged copy and submit only its verified ZIP.
set -euo pipefail
[[ $# == 0 ]] || { echo 'Usage: bash scripts/release-cli.sh' >&2; exit 2; }
bash scripts/release-preflight.sh
source scripts/package-cli.sh
version=$(cli_version)
base="mcclean-$version-$(uname -m)"
mkdir -p build/dist
work=$(mktemp -d "$PWD/build/release-cli.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
archive="$base.zip"
result="build/$base-notary-result.json"
log="build/$base-notary-log.json"
stage_cli "$work/$base" "$DEVELOPER_ID"
(
  cd "$work"
  COPYFILE_DISABLE=1 /usr/bin/zip -qrX "$archive" "$base"
  ditto -x -k "$archive" check
  cmp "$base/mcclean" "check/$base/mcclean"
  verify_cli "$work/check/$base" "$version"
  codesign --verify --strict -R='anchor apple generic and identifier "org.mcclean.cli"' "check/$base/mcclean"
  shasum -a 256 "$archive" > "$archive.sha256"
)

# Preserve the JSON even on rejection or interrupted network requests. Neither
# the results nor any credentials belong in the distributed archive.
submitted=0
xcrun notarytool submit "$work/$archive" --keychain-profile "$NOTARY_PROFILE" \
  --wait --output-format json >"$work/result.json" || submitted=$?
mv "$work/result.json" "$result"
id=$(plutil -extract id raw "$result" 2>/dev/null || true)
if [[ "$id" =~ ^[0-9A-Fa-f-]{36}$ ]]; then
  xcrun notarytool log "$id" "$work/log.json" --keychain-profile "$NOTARY_PROFILE"
  mv "$work/log.json" "$log"
else
  echo "Missing submission ID. Check $result and notarytool history before retrying." >&2
  exit 1
fi
if [[ "$submitted" != 0 || "$(plutil -extract status raw "$result")" != Accepted ]]; then
  echo "Apple did not accept this archive. Inspect $result and $log." >&2
  exit 1
fi

# Neither a standalone Mach-O nor a ZIP accepts a stapled ticket. Validate the
# online ticket and publish the exact submitted bytes to the local dist folder.
codesign --verify --strict --check-notarization "$work/check/$base/mcclean"
(cd "$work" && shasum -a 256 -c "$archive.sha256")
mv "$work/$archive" "$work/$archive.sha256" build/dist/
echo "Verified build/dist/$archive. Review $log before publishing."
