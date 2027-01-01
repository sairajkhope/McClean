#!/bin/bash
# Sign from the inside out. Never use --deep to create a signature.
set -euo pipefail
app=$1
identity=$2
stamp=--timestamp
if [[ "$identity" == "-" ]]; then stamp=--timestamp=none; fi
sign() {
  codesign --force --sign "$identity" --options runtime "$stamp" "$@"
}
helper="$app/Contents/Helpers/Standalone.app"
framework="$helper/Contents/Frameworks/Sparkle.framework"
version="$framework/Versions/B"
if [[ "$identity" == "-" ]]; then
  # Local builds have no team ID. Keep the upstream framework signature and
  # use an ordinary ad hoc signature for its host only.
  codesign --verify --strict --deep "$framework"
  codesign --force --sign - --timestamp=none "$helper"
else
  for service in "$version"/XPCServices/*.xpc; do
    sign --preserve-metadata=entitlements "$service"
  done
  sign "$version/Autoupdate"
  sign "$version/Updater.app"
  sign "$framework"
  sign "$helper"
fi
for binary in file-monitor daily-updates scanner; do
  sign "$app/Contents/MacOS/$binary"
done
sign "$app/Contents/Helpers/LightningMenu.app"
sign "$app"
codesign --verify --deep --strict --all-architectures "$app"
# Loading the CLI catches library-validation errors that codesign alone misses.
usage=$("$helper/Contents/MacOS/standalone" 2>&1 || true)
[[ "$usage" == *"Usage:"* && "$usage" == *"--probe"* ]] || {
  echo 'Standalone helper failed its offline startup test.' >&2
  exit 1
}
