# Pre-release security review

December 24, 2026 · McClean 0.4.1 · local source review, dependency checks and regression tests. This review was performed during development. Independent assessment and production distribution testing remain open.

## Findings and changes

| Area | Change | Verification |
| --- | --- | --- |
| Native code | Pin [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1) and [YARA 4.6.0](https://github.com/VirusTotal/yara/releases/tag/v4.6.0). Verify both downloads by SHA-256 and check the upstream framework signature. Compile a static YARA library with matching headers. | Compared vendored CLI files and license with upstream. Compiled local rules and exercised file events. |
| Storage and OAuth | Constrain state writes, check ownership and file type, refuse linked files and set private permissions through descriptors. Disconnect uses a file unlink. Invalid policy falls back to no installs. | Native tests cover symlinks, hard links, directories and history retention. |
| Cleanup | Reject parent traversal, recheck inode and change time around bounded duplicate reads, and lock developer artifacts with repository or secret markers for review. | Rust tests cover traversal, local checkouts, duplicate prefixes, replacements and changed nested files. |
| Updates | Require a protection callback for casks. Disable implicit Homebrew refresh and cap captured tool output at 16 MiB. Skip pruning unverified or unexpected restore folders, including displaced apps. | Mock updates fail closed when backup fails. Local tests exercise APFS cloning, atomic exchange and rejection of unsigned bundles. |
| Background workers | Limit queued paths, batch sizes and protocol messages. Recycle the scanner during long bursts. Stop stalled batches and count failures. | Integration checks exercise repeated events, worker exit and cold restart. |
| Packaging | Separate ad hoc and distribution signing. Test the standalone helper at runtime in addition to strict signature verification. | Local ZIP round-trip and missing-identity rejection. Apple notarization remains untested. |

The final lockfile scan with cargo-audit 0.23.0 reported 58 dependencies, zero vulnerabilities and zero warnings. The [RustSec](https://rustsec.org/) database revision was `6c06395c4661f1b5e775137d274fe4a5b7bab578`. This check covers known Rust advisories. Native code, OS components, external commands, feeds and provider services require separate review. Upstream YARA emits Apple deprecation warnings for legacy MD5 matching support. McClean uses SHA-256 for duplicate contents and dependency download verification.

## Remaining risks

- File checks and actions occur at different times. Another writer can change a file or directory between them. Remote checks also depend on provider identity and consistency.
- Local rules and FSEvents are best effort. No malware corpus, blocking extension, eviction race test or independent detection evaluation was used. The monitor never grants itself access or blocks launches.
- Scheduled previews contacted real services. Production auto-installation, OAuth consent, remote deletion, and restoration of a real application were excluded. External tools and the current user account remain trust boundaries.
- Validate public builds with Apple and a separate Mac before distributing binaries. The local helper uses an ad hoc signature to load the upstream framework. The distribution path signs both with the same Developer ID.

## Source hygiene

Gitleaks 8.30.1 scanned a source export with redaction enabled. It reported no matches. Actionlint 1.7.12 checked the workflow locally. Both checks are limited to the exported revision. GitHub-hosted execution and repository settings have yet to be verified.
