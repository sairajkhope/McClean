#!/bin/bash
# Offline readiness check. Never print keychain identity names, remote URLs or tokens.
set -uo pipefail
if [[ $# != 0 ]]; then echo 'Usage: bash scripts/release-preflight.sh' >&2; exit 2; fi
errors=0
ok() { printf 'OK     %s\n' "$*"; }
missing() { printf 'NEED   %s\n' "$*"; errors=$((errors + 1)); }
note() { printf 'NOTE   %s\n' "$*"; }

if [[ $(uname -s) != Darwin ]]; then
  missing 'Run the binary preflight on a Mac with Xcode.'
  exit 1
fi
if [[ ! -f Cargo.toml || ! -f ui/Info.plist ]]; then
  missing 'Run from the McClean source root.'
  exit 1
fi
ok "macOS $(sw_vers -productVersion) · $(uname -m)"
for tool in git cargo rustc rustfmt cargo-clippy cargo-audit python3 make codesign spctl ditto zip shasum; do
  command -v "$tool" >/dev/null || missing "Add $tool to PATH."
done
for tool in clang swiftc lipo notarytool stapler; do
  if xcrun --find "$tool" >/dev/null 2>&1; then
    ok "$tool available"
  else
    missing "Install Xcode and select a toolchain containing $tool."
  fi
done

if git rev-parse --verify HEAD >/dev/null 2>&1; then
  if changes=$(git --no-optional-locks status --porcelain --untracked-files=normal) && [[ -z "$changes" ]]; then
    ok 'Release checkout is clean.'
  else
    missing 'Review and commit the release revision, then check it out cleanly.'
  fi
  if [[ -z "$(git remote)" ]]; then
    note 'No Git remote configured. Set the intended repository before publishing.'
  else
    note 'Verify the release repository and CI results for this exact commit.'
  fi
else
  missing 'Use a Git checkout with a reviewed commit.'
fi
version=$(plutil -extract CFBundleShortVersionString raw ui/Info.plist 2>/dev/null)
build=$(plutil -extract CFBundleVersion raw ui/Info.plist 2>/dev/null)
if [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[0-9]+$ ]] &&
   [[ "$version" == "$(plutil -extract CFBundleShortVersionString raw ui/MenuInfo.plist)" ]] &&
   [[ "$build" == "$(plutil -extract CFBundleVersion raw ui/MenuInfo.plist)" ]] &&
   grep -Fxq "version = \"$version\"" Cargo.toml &&
   awk -v version="$version" '$0 == "name = \"mcclean\"" {getline; found = ($0 == "version = \"" version "\"")} END {exit !found}' Cargo.lock; then
  ok "Desktop, menu and Rust versions agree ($version, build $build)."
else
  missing 'Align app and menu versions, build numbers, Cargo.toml and Cargo.lock.'
fi

# Only count public metadata for valid signing identities. Do not export any key.
if summary=$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null |
    awk -F'"' '$2 ~ /^Developer ID Application: / {n++; if ($2 == ENVIRON["DEVELOPER_ID"]) matches++}
      END {print n+0, matches+0}'); then
  case "$summary" in
    "0 "*) missing 'Install a valid Developer ID Application certificate with its private key.' ;;
    *" 1") ok 'Selected Developer ID Application identity is available.' ;;
    *" 0") missing 'Set DEVELOPER_ID to the full name of an installed Developer ID Application identity.' ;;
    *) missing 'Resolve duplicate signing identities before signing.' ;;
  esac
else
  missing 'Could not check valid code-signing identities in Keychain.'
fi
if [[ -z "${NOTARY_PROFILE:-}" || "$NOTARY_PROFILE" == -* ]]; then
  missing 'Store credentials interactively with xcrun notarytool store-credentials and set NOTARY_PROFILE to the profile name.'
else
  note 'NOTARY_PROFILE is set. Offline preflight cannot confirm account access or agreements.'
fi
if (( errors )); then
  printf 'Binary preflight found %d unmet prerequisites. See docs/distribution.md.\n' "$errors"
  exit 1
fi
ok 'Offline binary prerequisites passed. No signing or submission performed.'
