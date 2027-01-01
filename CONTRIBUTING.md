# Contributing to Lightning McClean

Fork the repository and create a branch from `main`. Start with the workflow you want to improve. For a bug, include a short reproduction using disposable files, the expected result, your macOS version and the CPU architecture. Follow [the security policy](SECURITY.md) for sensitive reports.

## Build from a checkout

Use macOS 14 or later, a recent Xcode toolchain with Clang and libclang, Python 3, Make and stable Rust with Cargo, rustfmt and Clippy. The first build downloads locked crates and verifies a pinned YARA source archive. The desktop build also fetches Sparkle. No Apple account or signing identity is needed for local builds.

```sh
make cli
./target/release/mcclean doctor
./target/release/mcclean search ./src --query .rs --limit 5 --json
```

Use `make run` to build and open the desktop app. Test the CLI directly from `target/release` to leave an installed version untouched. See the [terminal guide](docs/cli.md), [agent setup](docs/mcp.md) and [Homebrew guide](docs/homebrew.md).

## Test your change

Start with a focused test. For example, after `make cli`, run `cargo test --locked --test clean` for terminal cleanup or `python3 tests/test_mcp.py` for the agent protocol. Run the integrated checks before opening a pull request.

```sh
make check
make -C endpoint check
make package package-cli
```

- `make check` covers Rust, Swift, branding, filesystem events, CLI installation, shell completions, MCP and Homebrew. With Homebrew installed, run `MCCLEAN_TEST_HOMEBREW=1 make check` to load the generated recipes into Homebrew's Ruby environment. This does not add a tap or install McClean.
- The live monitor test uses a temporary folder and local XProtect rules. Report unavailable rules or skipped checks in your pull request. The separate Endpoint Security tests exercise a synthetic policy without starting the host.
- Local packages use ad hoc signatures. Keep them out of public releases. The [release checklist](docs/release.md) covers source packaging and distribution.
- CI runs on macOS for pull requests and pushes to `main`. It also runs `cargo audit` and verifies the source ZIP from a clean checkout. Install cargo-audit separately to reproduce the dependency check locally.

## What to include in a pull request

Describe the affected workflow, risks and tests you ran. Keep changes focused and include a regression test. Use generated files and simulated package managers or cloud services. Tests must leave personal files, login items, account settings and installed software untouched.

Keep CLI scans headless. Preserve explicit cleanup approval, cancellation, stale-item checks and visible coverage limits. For performance changes, report workload, hardware, skipped work and measurements before and after. The [CLI benchmark](docs/performance-0.7.md) uses generated data. Remove personal paths, tokens and account details from logs and screenshots.

Contributions use the project's [MIT license](LICENSE). Preserve upstream notices with redistributed source.
