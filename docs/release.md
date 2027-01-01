# Release checklist

Use a trusted checkout with full Xcode, stable Rust, Clippy, rustfmt, Python 3 and cargo-audit. Build on macOS 14 or later in a private directory. [Public binary distribution](distribution.md) covers certificates, notarization, release targets and clean-install testing.

## Local candidate

1. Check the version in Cargo.toml, Cargo.lock, ui/Info.plist, ui/MenuInfo.plist, ui/Main.swift, README and CHANGELOG. Increment both bundle build numbers.
2. Run `make check`, `cargo audit`, `make -C endpoint check` and `make package package-cli`. Confirm the file monitor test exercised local rules. Review Sparkle and YARA releases separately. The isolated Endpoint Security lab stays outside standard builds.
3. Use `make background-bench` on a test account. This contacts package registries and app feeds. Compare results against the [0.7.0 benchmark](performance-0.7.md) on the same workload and hardware before making performance claims.
4. Review and commit the candidate. Run `make source` against clean HEAD. Inspect the archive for personal data, credentials and unrelated files. Extract it in a temporary directory and run `make check` from the extracted source. Verify each checksum in `build/dist`.
5. Run macOS CI against the release commit. A reviewed source-only release can ship independently of Apple signing. Keep all ad hoc `-local` artifacts out of public releases.

## Workflow checks

- Record the revision, hardware, OS, architecture and result against the [candidate checklist](parity.md). Include failures and skipped cases.
- Keep the desktop closed. Run `mcclean space . --json`, redirect `mcclean space .` to a pipe and try an invalid command. Confirm no scan or error opens a window. Run `mcclean open` before and after registering Lightning McClean, including alongside an old McClean.app. Confirm the current app reopens without a new scan or duplicate process.
- Exercise [terminal cleanup](terminal-cleanup.md) with disposable generated data. Verify preview, cancellation, exclusions, stale-item rejection, individual selection and restoration from Trash. Test the [optional MCP server](mcp.md) from the extracted archive and run the [incremental test](space-index.md#testing) on local APFS.
- Test opt-in schedule installation and removal after login, preview and update of disposable packages, interrupted installs, a signed app rollback and a disposable cloud account. Keep production data and credentials separate.

## Source-only beta

Use `make source tap` on the reviewed commit. Publish the versioned source ZIP and its SHA-256 receipt on a GitHub prerelease tagged `vVERSION`. The numeric tag and archive filenames must match the package version. Only attach the source ZIP and its checksum. Check that anonymous downloads match before publishing the two formulas in `build/homebrew/Formula` to the [tap](homebrew.md#publish-a-source-update). Smoke-test both installs and `brew test`. An ordinary `brew upgrade` picks up newer formula versions. The desktop app cannot update its own Homebrew installation.

## Developer ID distribution

Run `make release-preflight` offline. Resolve missing prerequisites using the [step-by-step distribution guide](distribution.md). When authorized to submit a reviewed artifact to Apple, use `make release-cli` for the standalone CLI or `make release` for the app. Both require Developer ID signing and notarization. Neither publishes anything to GitHub.

## GitHub

- Enable private vulnerability reporting, review Actions permissions and require the macOS check before merging. Never pass production certificates to pull requests.
- Verify each downloaded archive on a clean Mac, including quarantine and first launch. Document which architectures and macOS versions were exercised.
- Tag the reviewed commit and draft release notes from CHANGELOG. Include known limitations, supported features, migration instructions and any manual recovery steps. Disable existing Lightning McClean jobs before moving the app, then re-enable them from the final location.
- Attach only the reviewed source, verified distribution archives and corresponding SHA-256 checksums. Review the draft before publishing.
