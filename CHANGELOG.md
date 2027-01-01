# Changelog

## 0.7.0 beta · January 1, 2027

- Preview cleanup in Terminal, select multiple batches without rescanning and move confirmed items to the user’s Trash. Scripts must supply exact reviewed IDs and explicit confirmation.
- Run unified Smart Scan, folder comparisons, foreground growth monitoring, local diagnostics and online update checks. Configure exclusions and defaults. Use the terminal dashboard or Bash, Zsh and Fish completions.
- **CLI migration** — Bare piped scans now return paginated version 1 JSON. Request explicit page limits and inspect verification counts. Check per-command read-only status in the schema. MCP cleanup previews withhold actionable IDs.
- Inspect single files, nested ZIP, TAR and gzip members and scan coverage. Choose focused or all-file monitoring after writes. Request a second opinion from a separately installed ClamAV engine. An experimental Endpoint Security host remains outside shipped packages.
- Opt into global npm patch installs separately. Scheduled runs recheck offers and policy and checkpoint progress. Installation sources remain off by default.
- Install and upgrade the CLI and desktop app independently from the [Homebrew tap](https://github.com/sairajkhope/homebrew-tap). This beta ships as source. Developer ID signing and notarized downloads are deferred.

## 0.6.0 · Smart Scan and incremental storage release candidate

- Run every CLI scan headlessly, including redirected scans with relative paths. Use `mcclean open` to open or focus the optional desktop app.
- Review cleanup, Downloads duplicates, Downloads protection, sleep blockers and optional update checks from one screen. Stopping a run preserves completed checks.
- Reuse unchanged folder measurements on eligible large APFS scans for up to two minutes. Use the treemap or request a full scan. Growth rules prepare review lists from size snapshots.
- Review similar photos, app leftovers, selected caches, developer environments and potential duplicate model files. Inspect Mail Downloads and Trash in Finder.
- Inspect supported archive members within size and time limits. Review quarantine and restore operations. New Downloads isolation is opt-in for the session.
- Inspect resource trends, accessory batteries and external drives from the menu. Run internet tests on demand. Review browser settings, snapshots and maintenance commands.
- Check six additional publishers manually. Search individual linked cloud accounts recursively and inspect remote duplicate candidates.
- Use the optional project-scoped read-only MCP server from the standalone CLI package. Storage and search commands load no archive reader.
- Keep the experimental Endpoint Security library separate from normal builds. No system-wide blocking is enabled.

## 0.5.0 · Menu bar and terminal release candidate

- Open the Lightning menu for live CPU, memory, power, network and storage details. Inspect active apps or start Smart Scan. Sampling pauses when the menu closes.
- Run the read-only Rust CLI from a terminal or coding agent. Discover commands with `mcclean schema --json`. Search by relative path with bounded output.
- Press ⌘K to find a tool and ⌘F to filter a report. Search paths and types with a temporary index that reuses earlier matches.
- Protect files, apps and projects from local cleanup with persistent exclusions. Excluded rows stay visible for review.
- Reduce duplicate scan work by checking both ends of large files and hashing small candidates once. Recheck full hashes before cleanup.
- Added a [user guide](docs/guide.md), [agent examples](docs/cli.md), [coverage checklist](docs/parity.md) and [benchmarks](docs/performance.md).

## 0.4.4 · Memory and menu bar release candidate

- Hand off idle windows to a lightweight menu host that loads the existing SwiftUI popover on demand.
- Reduce temporary allocation and registry concurrency during read-only global npm checks.
- Added [memory measurements](docs/memory.md) for desktop results, the scanner and live package checks.

## 0.4.3 · Lightning McClean release candidate

- Rebranded the desktop app, menu bar, app icon and distribution bundles.
- Introduced a shared lightning mark, warm porcelain surfaces, citron actions,
  refined navigation and a redesigned Overview with quieter live metrics.
- Updated secondary screens and added editable SVG assets and a brand guide.
- Preserved bundle IDs, local data, preferences and existing account identifiers.
  Disable optional schedules before switching app locations, then re-enable them.
- Added Space Explorer back navigation, cached Large Files filtering and clearer
  selections, empty states and review sheets throughout the app.
- Fixed schedule initialization, cancellation of update checks, privacy tab
  refreshes and power-log duration parsing. Deferred XProtect status queries.
- Added [workflow tests and measurements](docs/workflow-audit.md).

## 0.4.2 · Release candidate

- Continue cleaning from the same scan after a Trash or local iCloud operation. Keep filters and totals current, collapse duplicate groups with only one copy left and lock changed results until a fresh scan.
- Show project names, relative paths and build guidance. Review the number of selected items outside the current filter before confirming.
- Reuse filtered rows and group totals across checkbox changes. Keep project and model results while switching Developer Cleanup tabs. Preserve the previous report if a rescan fails or is canceled.
- Recheck project markers before moving generated folders. Keep remaining cloud account and Docker results available after individual removals.

## 0.4.1 · Release candidate

- Reuse local YARA rules during bursts of file changes, release the worker after six quiet seconds and wake the monitor on demand.
- Refresh Sparkle to 2.11.1 and YARA to 4.6.0. Verify downloaded archives and include dependency notices in app bundles.
- Recheck file identity while hashing. Keep developer folders containing Git, Mercurial, Subversion, .ssh or .env markers locked for review.
- Harden OAuth and policy storage, bound tool output, prevent implicit Homebrew refreshes, and preserve displaced apps during restore point pruning.
- Add a combined background benchmark, regression tests, GitHub checks and separate local and notarized packaging paths.

Disable existing McClean background jobs before replacing or moving the app. Re-enable them from the new location. Existing storage history is retained.
