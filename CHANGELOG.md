# Changelog

## 0.4.1 · Release candidate

- Reuse local YARA rules during bursts of file changes, release the worker after six quiet seconds and wake the monitor on demand.
- Refresh Sparkle to 2.11.1 and YARA to 4.6.0. Verify downloaded archives and include dependency notices in app bundles.
- Recheck file identity while hashing. Keep developer folders containing Git, Mercurial, Subversion, .ssh or .env markers locked for review.
- Harden OAuth and policy storage, bound tool output, prevent implicit Homebrew refreshes, and preserve displaced apps during restore point pruning.
- Add a combined background benchmark, regression tests, GitHub checks and separate local and notarized packaging paths.

Disable existing McClean background jobs before replacing or moving the app. Re-enable them from the new location. Existing storage history is retained.
