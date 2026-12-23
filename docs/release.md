# Release checklist

Use a new, clean checkout on a Mac with Xcode, Rust stable, Clippy, rustfmt, Python 3 and cargo-audit. Use a trusted, non-shared build directory. The build targets the host architecture and macOS 14 or later. Keep signing keys in Keychain.

## Local candidate

1. Check versions in Cargo.toml, Cargo.lock, ui/Info.plist, ui/Main.swift, README and CHANGELOG. Increment CFBundleVersion.
2. Run `make check`, `cargo audit` and `make package`. Verify the monitor test ran on a machine with local rules. Review Sparkle and YARA releases separately. Dependabot covers Cargo and Actions only.
3. Run `make background-bench` on a test account. It queries live package registries and app feeds. Review errors and limits in [the benchmark notes](background.md).
4. Commit reviewed files, then run `make source`. This archives the clean HEAD. Extract it in a temporary location and check that `make check` works. A source-only release can ship independently of Apple signing.
5. Inspect the archive for personal data, credentials and unrelated files. Local ZIPs marked `-local` are ad hoc builds. Keep them off public binary releases.

## Developer ID distribution

Follow [Apple’s notarization requirements](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution). Install a Developer ID Application certificate and its private key. Configure a Keychain profile with `xcrun notarytool store-credentials` interactively. Keep credentials out of source and CI logs. On a clean, reviewed revision, run the following only when ready to submit the app to Apple.

```sh
export DEVELOPER_ID='Developer ID Application: Name (TEAMID)'
export NOTARY_PROFILE='your-keychain-profile'
make release
(cd build/dist && shasum -a 256 -c *.sha256)
```

The packaging script signs nested executables first with hardened runtime and secure timestamps. It checks the helper starts, submits a ZIP to Apple, requires Accepted, staples the app, repacks it and checks the extracted result with codesign, stapler and Gatekeeper. Review `build/notary-result.json` and the Apple submission log. The script never publishes to GitHub.

## GitHub

- Enable private vulnerability reporting, review Actions permissions and require the macOS check before merging. Never pass production certificates to pull requests.
- Verify a fresh installation on another Mac, including a quarantined download. Test scan, cancellation, opt-in agent removal, update preview, a disposable app rollback and a disposable cloud account. Document which architectures and macOS versions were exercised.
- Tag the reviewed commit and draft release notes from CHANGELOG. Attach the source ZIP, any successfully notarized architecture ZIPs and their SHA-256 checksums. Review the draft before publishing. Mention known limits and migration steps. Disable existing McClean jobs before moving the app, then re-enable from its final location.
