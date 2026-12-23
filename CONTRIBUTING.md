# Contributing

Use a Mac with Xcode, Python 3 and stable Rust with rustfmt and Clippy. Run `make check` from the repository root. The first build downloads pinned native dependencies. Use `make package` to exercise local code signing and ZIP verification. No Apple account is required for these checks.

Keep changes focused. Add an isolated regression test to `tests/scans.rs`, `tests/Native.swift` or `tests/monitor.sh`. Use generated files and simulated writes. Never require an actual user account, cloud deletion, privileged permissions or an upgrade to run the suite. Preserve explicit review, cancellation, revalidation and visible skipped counts.

Explain the affected workflow, risk and verification in a pull request. For background changes include idle and sustained measurements with workload and hardware details. Remove local paths, tokens and account details from attachments. Report sensitive findings through [the security policy](SECURITY.md).

Contributions are licensed under the project’s [MIT license](LICENSE). Keep upstream notices with redistributed source.
