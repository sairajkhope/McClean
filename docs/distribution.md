# Public macOS distribution

Use this runbook to ship the desktop app and standalone CLI directly from GitHub. A [reviewed source release](release.md) can ship independently. Each binary target signs and submits its own artifact to Apple. None of the targets creates a GitHub release, activates a login job or installs the experimental [Endpoint Security host](endpoint.md).

## 1. Check the signing Mac

Run the following from a trusted macOS checkout. It checks the local toolchain, repository, version numbers and available signing identities. It does not print certificate names or remote URLs, read stored credentials, contact Apple, sign anything or submit a build.

```sh
make release-preflight
```

`NEED` items must be resolved for the binary targets. `NOTE` items identify checks a maintainer must complete separately. A missing remote does not block a local build. Ensure the correct remote and repository visibility before sharing anything. Run `git status --short` and review the changes you intend to release. Build from a clean checkout of the reviewed revision with successful macOS CI. Do not provide signing secrets to untrusted PR jobs.

Use full Xcode with the active developer directory pointing to it. Install stable Rust, Clippy, rustfmt and cargo-audit on the release account's PATH. These commands help diagnose a missing tool.

```sh
xcode-select -p
xcrun --find notarytool
xcrun --find stapler
cargo audit --version
```

## 2. Set up Apple signing once

1. Use an Apple Developer Program team authorized for distribution. Follow [Apple's Developer ID certificate instructions](https://developer.apple.com/help/account/certificates/create-developer-id-certificates). Ask the Account Holder to arrange a **Developer ID Application** identity for this signing Mac. This covers the app and the CLI in ZIP archives. An installer package would have a separate signing requirement.
2. Install the certificate in Keychain with its corresponding private key. Locally inspect `security find-identity -v -p codesigning`. Choose the full quoted name beginning with `Developer ID Application`. Never send private keys or exported keychains to a repository or chat.
3. Store notary credentials once using an interactive prompt. An Apple Account with its team ID and an app-specific password is one option. See [Apple's notary workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) for API key alternatives. Enter secrets at the prompt, outside shell history and CI logs.

```sh
xcrun notarytool store-credentials mcclean-notary
export DEVELOPER_ID='Developer ID Application: Your Team Name (TEAMID)'
export NOTARY_PROFILE=mcclean-notary
make release-preflight
```

Set the two nonsecret identifiers in each signing session. Preflight checks that a profile name is supplied. The account, credentials, Apple agreements and connectivity still require online verification. If needed, explicitly test access with `xcrun notarytool history --keychain-profile "$NOTARY_PROFILE"`. That request contacts Apple and can return private submission details.

## 3. Build and submit the reviewed artifact

First run the [local release checks](release.md). Keep signing, interactive Keychain access and uploads on a trusted release Mac. Running either command below performs a **real upload to Apple's notary service**. Run only the targets you intend to distribute.

```sh
make release-cli
make release
```

| Target | What gets verified | Public artifact under `build/dist` |
| --- | --- | --- |
| `make release-cli` | Developer ID, hardened runtime, secure timestamp, extracted executable and CLI smoke tests, accepted submission and online code ticket | `mcclean-VERSION-ARCH.zip` |
| `make release` | Signed nested helpers, signed app, accepted submission, stapled app ticket, extracted signature and Gatekeeper assessment | `Lightning-McClean-VERSION-ARCH.zip` |
| `make source` | Clean Git HEAD and source checksum | `Lightning-McClean-VERSION-source.zip` |

Each archive has a neighboring `.sha256` file. The binary packages target one architecture. Test and build on the appropriate Mac for each architecture advertised. The local `-local.zip` and `-local.tar.gz` archives have ad hoc signatures and are for local testing only.

The CLI ZIP contains `mcclean-VERSION-ARCH/` with the executable, completions, docs, notices, an optional Python MCP server and an agent example. [Apple's stapling rules](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) allow stapling the app bundle. Neither a standalone executable nor a ZIP can be stapled. The CLI release script verifies the online ticket with `codesign --check-notarization` and retains the submitted bytes. Plan for an internet connection during first-run verification of the downloaded CLI. Code signing covers the executable. Verify the ZIP checksum before trusting the accompanying scripts, docs or shell completions. See [Apple's packaging guidance](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).

## 4. Verify and publish

Review `build/mcclean-VERSION-ARCH-notary-result.json`, the corresponding `-notary-log.json` and `build/notary-result.json` for the app. Review Apple warnings even when accepted. To retrieve an app log, use its submission ID.

```sh
id=$(plutil -extract id raw build/notary-result.json)
xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE"
```

If a submission times out, inspect `notarytool history` and `notarytool info` before retrying. If rejected, follow [Apple's troubleshooting guidance](https://developer.apple.com/documentation/security/resolving-common-notarization-issues). Fix the issue, rebuild and verify a newly accepted submission. Never publish a previous archive solely because it still exists under the expected filename.

Verify each intended checksum from the directory containing its archive. These commands check the CLI built on this Mac.

```sh
version=$(plutil -extract CFBundleShortVersionString raw ui/Info.plist)
arch=$(uname -m)
(cd build/dist && shasum -a 256 -c "mcclean-$version-$arch.zip.sha256")
```

Download the candidate through a browser on a clean Mac. Keep quarantine metadata intact. Verify first launch, standalone operation without the desktop app, shell completions and the [release scenarios](release.md). Test automatic updates and recovery on disposable data. Record OS and architecture. Publish the reviewed tag, exact verified archives and checksums only after those checks. Keep raw submission logs private. Update the [Homebrew formula](homebrew.md) using the final CLI ZIP and digest for each tested architecture.
