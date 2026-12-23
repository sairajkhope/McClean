# Combined background benchmark

December 24, 2026 · McClean 0.4.1 release candidate

The candidate used **43% less aggregate CPU time** in this two-minute run. Median resident memory rose by about 30 MiB during continuous writes because the scanner retained compiled rules between batches. Eight seconds after the burst, combined RSS was 89.9 MiB. The monitor alone accounted for 8.1 MiB of that figure.

| Measurement | 0.4.0 | 0.4.1 |
| --- | ---: | ---: |
| Idle menu and monitor RSS, sum of medians | 88.2 MiB | 88.7 MiB |
| Idle CPU change over about 20 seconds | <0.01 s | <0.01 s |
| Median combined RSS during writes | 89.6 MiB | 119.5 MiB |
| Sampled peak combined RSS, including external tools | 346.1 MiB | 307.2 MiB |
| Aggregate CPU time including sampling | 19.92 s | 11.34 s |
| Wall time including queue drain | 121.03 s | 121.39 s |
| Files written | 3,840 | 3,840 |
| Scan operations | 3,840 | 3,845 |
| Reported skips, drops and errors | 0 | 0 |

The candidate checked five signed standalone feeds with zero requiring review. The baseline harness captured the check’s exit status only. A preliminary candidate failed to load the standalone helper. That run was excluded, the local signing procedure was fixed and the entire comparison workload was repeated for the candidate.

The previous implementation started a scanner and compiled signatures for every batch. The new monitor waits for events, coalesces paths, sends up to 512 at a time, and keeps the scanner for up to 60 batches or six quiet seconds. The only periodic idle timer is a one-minute monitor heartbeat.

## Scope and method

The machine was an Apple M3 Max with 64 GiB RAM running macOS 27.2.1 on battery. The baseline was the preceding local 0.4.0 build. Each measurement used the same 21 idle samples about one second apart, then 32 new harmless scripts per second for 120 seconds. The harness exercised these compatible background paths together.

- A SwiftUI menu bar test host used the app’s Companion view and models with the menu closed. The host excludes an existing desktop window and its retained state.
- The packaged monitor received real FSEvents in a temporary tree. Production monitoring also covers Downloads, replacing the separate foreground watcher. The fixture leaves unrelated personal files outside the test.
- A concurrent Storage Time Machine capture and save traversed 16,384 files and 64 subdirectories, then validated its history record.
- The daily helper ran its live report-only check for Homebrew, global npm and signed standalone feeds. No installation, Homebrew refresh or account changes were requested. On-demand cloud, Docker and privacy operations have no continuously running worker.

The harness invoked jobs directly without registering login items, waiting for a scheduled hour or enforcing AC and inactivity gates. Scheduled checks do not normally run this frequently. This exercise excludes production whole-volume traffic, pre-execution protection, long-term energy use and real update installation. The [earlier competitor runs](benchmark.md) used open desktop windows and different settings. A direct cross-product background speed ratio would be misleading.

Samples sum RSS across tracked processes and descendants, including package managers. Shared mappings can be counted twice and short spikes can fall between samples. CPU is the change in child resource usage including the sampler, process startup, checks and shutdown. This is an aggregate estimate. Counts describe scan operations. FSEvents can coalesce writes or report a path more than once, so the total alone cannot prove unique coverage. The live registry state, caches and other system activity varied. A separate build ran during part of the candidate test. These single runs establish a local observation only.

## Reproduce

Run from the project root in a graphical macOS session with compatible XProtect rules. Live checks contact registries and app publishers. Omit `--live-check` for a local-only run. The default `make background-bench` uses 180 seconds.

```sh
make bench-helper
python3 scripts/background_benchmark.py --seconds 120 --live-check
```

Use `--app /path/to/previous.app` to test a saved bundle with the same harness. The raw measurements are in [background.json](background.json).
