#!/bin/bash
set -euo pipefail
mode=${1:-local}
case "$mode" in
  local) identity=- ;;
  release)
    identity=${DEVELOPER_ID:-}
    if [[ "$identity" != "Developer ID Application: "* ]] ||
       ! security find-identity -v -p codesigning | grep -Fq "\"$identity\""; then
      echo 'A valid Developer ID Application identity and private key are required.' >&2
      exit 1
    fi
    : "${NOTARY_PROFILE:?Set a notarytool keychain profile name.}"
    [[ -z "$(git status --porcelain)" ]] || { echo 'Commit or remove pending changes before release.' >&2; exit 1; }
    ;;
  *) echo 'Expected local or release' >&2; exit 2 ;;
esac
version=$(plutil -extract CFBundleShortVersionString raw ui/Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
grep -Fxq "version = \"$version\"" Cargo.toml
arch=$(uname -m)
base="Lightning-McClean-$version-$arch"
if [[ "$mode" == local ]]; then base="$base-local"; fi
mkdir -p build/dist
work=$(mktemp -d "$PWD/build/archive.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/Lightning McClean.app"
ditto "build/Lightning McClean.app" "$app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]]
bash scripts/sign.sh "$app" "$identity"
if [[ "$mode" == release ]]; then
  ditto -c -k --keepParent "$app" "$work/submit.zip"
  xcrun notarytool submit "$work/submit.zip" --keychain-profile "$NOTARY_PROFILE" \
    --wait --output-format json > "$work/result.json"
  cp "$work/result.json" build/notary-result.json
  [[ "$(plutil -extract status raw "$work/result.json")" == Accepted ]] || {
    echo 'Apple did not accept the build. See build/notary-result.json.' >&2
    exit 1
  }
  xcrun stapler staple "$app"
fi
ditto -c -k --keepParent "$app" "$work/$base.zip"
ditto -x -k "$work/$base.zip" "$work/verify"
verified="$work/verify/Lightning McClean.app"
codesign --verify --deep --strict --all-architectures "$verified"
if [[ "$mode" == release ]]; then
  xcrun stapler validate "$verified"
  spctl --assess --type execute --verbose=2 "$verified"
fi
"$verified/Contents/MacOS/scanner" --help >/dev/null
(cd "$work" && shasum -a 256 "$base.zip" > "$base.zip.sha256")
mv "$work/$base.zip" "$work/$base.zip.sha256" build/dist/
echo "Verified build/dist/$base.zip"
