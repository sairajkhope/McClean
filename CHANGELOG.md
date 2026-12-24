# Changelog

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
