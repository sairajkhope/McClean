<p align="center">
  <img src="assets/brand/app-icon.svg" width="90" height="90" alt="">
</p>

<h1 align="center">Lightning McClean</h1>

<p align="center">
  Find large files, track storage growth and review cleanup before anything moves.<br>
  Rust scanner · SwiftUI desktop and menu bar · Headless CLI · MIT
</p>

<p align="center">
  <a href="#install-with-homebrew">Install</a> ·
  <a href="docs/guide.md">User guide</a> ·
  <a href="docs/cli.md">Terminal and agents</a> ·
  <a href="docs/parity.md">Feature coverage</a> ·
  <a href="docs/performance-0.7.md">Benchmarks</a>
</p>

<p align="center">
  <img src="assets/screenshots/developer.png" width="70%" alt="Developer Cleanup with one generated Rust target selected and six other projects available for review">
  <img src="assets/screenshots/menu.png" width="26%" alt="Lightning menu showing storage, CPU, memory, battery, network, alerts and Smart Scan">
</p>

**[0.7.0 beta](https://github.com/sairajkhope/McClean/releases/tag/v0.7.0) · macOS 14 or later · MIT.** Lightning McClean runs locally with no account, subscription or telemetry. Start with the standalone terminal tool, the desktop app or both. Background jobs are opt-in. Screenshots use sample data.

## Install with Homebrew

[Homebrew](https://brew.sh/) builds McClean from the published source archive on your Mac. The formulas verify its SHA-256 checksum and install Rust as a build dependency. This beta ships source only. The desktop build uses a local ad hoc signature and a pinned Sparkle framework. It has no Apple notarization.

**Terminal and coding agents** · Requires the Xcode Command Line Tools or Xcode.

```sh
brew install sairajkhope/tap/mcclean
mcclean doctor
mcclean clean --developer . --dry-run
```

**Desktop and menu bar** · Requires full Xcode. The app includes its own scanner.

```sh
brew install sairajkhope/tap/mcclean-desktop
open "$(brew --prefix mcclean-desktop)/Lightning McClean.app"
```

**Updates** · McClean itself updates through the [Homebrew tap](https://github.com/sairajkhope/homebrew-tap). Run `brew update`, then `brew upgrade sairajkhope/tap/mcclean` or `brew upgrade sairajkhope/tap/mcclean-desktop`. Disable any McClean login jobs and quit the desktop app before upgrading it. Re-enable the jobs from the updated app. See [installation, upgrades and removal](docs/homebrew.md).

## Build from source

Use a Mac with a recent Xcode toolchain including Clang and libclang, stable Rust with Cargo and edition 2024 support, Python 3 and Make. To build the beta without Homebrew, clone the release tag and choose a command below.

```sh
git clone --branch v0.7.0 --depth 1 https://github.com/sairajkhope/McClean.git
cd McClean
```

| Command | Result |
| --- | --- |
| `make run` | Build and open `build/Lightning McClean.app` |
| `make cli` | Build the standalone CLI at `target/release/mcclean` |
| `make install-cli` | Build and install `mcclean` in `~/.local/bin` without sudo |
| `make check` | Run Rust, Swift, monitor, branding and CLI installation checks |

The first build downloads locked Rust dependencies and verifies a pinned YARA source archive. The desktop build also verifies Sparkle. Builds target your Mac’s architecture. Local app and CLI packages use ad hoc signing. Developer ID distribution and notarization are pending. See the [release checklist](docs/release.md), [binary distribution steps](docs/distribution.md) and [Homebrew packaging guide](docs/homebrew.md).

## Start with Smart Scan

Choose **Start Smart Scan** on Overview. McClean checks cleanup candidates, exact duplicates in Downloads, local protection rules in Downloads and sleep blockers. Each check runs separately so you can skip a slow step or cancel and review the completed ones. One file can appear in several checks. Review each list before making changes. Online update checks require consent for this session.

![Smart Scan with four local reports and an optional online update check](assets/screenshots/smart.png)

## Start with one folder

1. Open **Developer Cleanup**, choose a projects folder and scan. Review the project name, path and age before selecting generated files. Removing a Rust `target` directory can remove binaries you still use and requires a rebuild.
2. Press **⌘F** to filter the report by path or type. **Exclusions** locks files, apps and projects against reviewed desktop cleanup. Confirmed moves leave the remaining results available for another selection.
3. Press **⌘K** and search for `snapshot` to open **Storage Time Machine**. Capture a baseline and compare it later to see which folders grew. Snapshots store names and sizes only.
4. Turn on **System Monitor → Show in menu bar**. Click the lightning bolt to inspect storage, CPU, memory, battery, network traffic, protection and the last update check. Metric sampling pauses when you close the menu.

## Terminal and coding agents

If you used `make install-cli`, put `~/.local/bin` on your PATH. The CLI works independently of the desktop app. Only `mcclean open` requests a McClean window. The optional `tui` dashboard stays in Terminal.

```sh
mcclean doctor
mcclean smart --all
mcclean clean --developer . --dry-run
mcclean search . --query .zip --limit 10 --json
mcclean watch . --once --json
mcclean schema --json
```

**Start with a preview.** Run `mcclean clean --developer . --interactive` to select generated folders, review their paths and confirm a move to Trash. Protected or changed items stay locked. You can select another batch without a full rescan. [Terminal cleanup](docs/terminal-cleanup.md) explains recovery and how scripts can submit approved IDs. The CLI never empties Trash.

[Smart Scan](docs/cli-smart.md) checks cleanup candidates, Downloads duplicates, local malware rules and sleep blockers. Add `--updates` for online checks. [Update checks](docs/cli-updates.md) in Terminal are report-only. Set up [daily checks and optional installs](docs/automatic-updates.md) in the desktop app.

For agents, `schema --json` describes each command and its read-only status. Piped reports use bounded JSON by default. Check the exit status, `ok`, skips, page limits and stage coverage. `watch` streams JSON Lines. See the [CLI guide](docs/cli.md) and [Python example](examples/agent_scan.py).

The optional [MCP server](docs/mcp.md) exposes six read-only tools for one project. By default an agent can inspect storage, large files and cleanup eligibility. Path search, content hashing and malware checks require separate opt-ins. The server withholds actionable cleanup IDs.

## What else is included

| Workflow | Available now |
| --- | --- |
| Storage | [Incremental Space Explorer](docs/space-index.md), an interactive [treemap](docs/treemap.md), large files, exact duplicates, [Similar Photos](docs/photos.md) and [storage growth alerts](docs/automation.md) |
| Developer tools | Generated build folders, local models, dangling Docker images, [runtimes, SDKs and simulators](docs/environments.md) |
| Apps | Uninstaller, [leftovers and deep cleanup](docs/deep-clean.md), Homebrew, npm, eligible signed Sparkle updates, rollback and [six optional publisher checks](docs/vendors.md) |
| Cloud | Synced files, local iCloud download removal and optional [Google Drive, Dropbox and OneDrive accounts](docs/cloud.md) through rclone |
| Mac health | [Menu bar and Resource Detective](docs/menu.md), battery history, startup items, [privacy and maintenance](docs/system-care.md), [archive inspection, quarantine and restoration](docs/protection.md) |

**No account or model download is required.** Space Explorer listens for local filesystem changes while a folder is open. It can reuse unchanged top-level measurements for two minutes on eligible large APFS scans. Use **Full Scan** for a fresh measurement. Similar Photos compares small image fingerprints locally. Neither workflow sends file contents to an AI service.

The [feature checklist](docs/parity.md) describes each workflow and its limits. The optional file monitor offers **Focused** and **All File Types** scopes. Both can miss events. System-wide launch blocking is an [unshipped developer experiment](docs/endpoint.md).

## Benchmarks

On an Apple M3 Max with 64 GiB of memory and macOS 27.2.1, both apps reported the same 256 MiB of generated projects. We sampled the main processes together 21 times with both results windows open after a full scan.

| Results window | Median resident memory | Median physical footprint |
| --- | ---: | ---: |
| Lightning McClean 0.7.0 · Space Explorer | 127.0 MiB | 49.7 MiB |
| CleanMyMac 5.8.0 · Space Lens | 367.1 MiB | 254.5 MiB |

This comparison excludes helpers and scan-time peaks. We did not compare scan speeds or malware detection. The McClean CLI is **1.41 MiB** in the tested arm64 build.

| McClean CLI workload | Median time | Median peak resident memory |
| --- | ---: | ---: |
| Space scan · 65,664 entries | 70.18 ms | 3.81 MiB |
| Developer cleanup preview · 32 generated folders | 59.86 ms | 4.00 MiB |
| Smart Scan · 512 files, 522 rules, offline | 316.47 ms | 29.38 MiB |

With the menu closed and focused file monitoring active, the two helpers used 74.6 MiB median resident memory and 14.9 MiB median physical footprint. Under file activity, a snapshot and an online update preview, the process group peaked at 284.6 MiB sampled resident memory, including 172.0 MiB from npm.

[Method and reproduction](docs/performance-0.7.md) · [Measurements](docs/performance-0.7.json) · [Earlier desktop comparison](docs/performance-0.6.md) · [CleanMyMac X and Mole tests](docs/benchmark.md)

## Safety and privacy

- Keep backups. Local cleanup rechecks selected paths and moves eligible items to Finder’s Trash after review. Lightning McClean never empties Trash. Logical file sizes can differ from reclaimed space.
- Docker image removal and direct cloud deletion have separate confirmations and recovery limits. Cloud deletion can affect other devices and collaborators. [Cleanup exclusions](docs/guide.md#finding-and-protecting-files) cover reviewed local Trash moves, quarantine and iCloud download removal. Remote deletion uses separate safeguards.
- Update checks contact package registries and publishers. Direct cloud accounts require provider authorization. Disable scheduled jobs before moving the app, then enable them from its final location.
- The [file monitor](docs/guide.md#optional-background-file-monitor) inspects accessible files after changes. For a separate local scan, the CLI can use an [installed ClamAV engine](docs/second-engine.md). It can miss files and events. A clean report cannot guarantee safety.
- Scan reports may reveal private paths. Redact them before sharing. Report security concerns using [SECURITY.md](SECURITY.md).

## Contributing and license

Read the [contributor guide](CONTRIBUTING.md), [changelog](CHANGELOG.md), [workflow audit](docs/workflow-audit.md) and [brand guide](docs/brand.md).

Lightning McClean is [MIT licensed](LICENSE), independently developed and unaffiliated with MacPaw. See the [reference notes](docs/reference.md), [Sparkle license](vendor/sparkle-cli/LICENSE) and [YARA license](docs/YARA-LICENSE.txt). The app and CLI archives include dependency notices.
