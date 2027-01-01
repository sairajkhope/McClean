# Lightning McClean 0.4.3 workflow audit

This pass covers the 17 SwiftUI destinations, the menu bar and the review sheets.
The [brand guide](brand.md) defines the appearance. The changes reuse the existing
palette, type, bolt artwork, panels and controls. They add no dependencies or services.

## What changed

| Area | Behavior to verify |
| --- | --- |
| Overview, About and menu bar | The compact sidebar fits at 990 × 700. Open from the menu bar stays on the current page. The menu samples CPU afresh when it opens. |
| Smart Scan and System Junk | Search paths, clear search, filter by category and inspect the count of selected results hidden by filters. Bulk selection applies only to unlocked results in a specific category. |
| Developer Cleanup | Projects and AI models keep their own reports when switching scopes. Selection resets on scope changes. A completed batch leaves the other results available. Docker distinguishes an initial check, an error and a successful empty list. |
| Large Files | Increasing the threshold filters memory. Going below the scanned minimum starts a scan. Canceling restores the previous threshold and selection. A successful fresh scan clears selection. |
| Duplicates | Select extra copies respects manual choices and keeps at least one file per group. Remaining single copies leave the list after cleanup. |
| Space Explorer | Back or Command–[ restores the previous report and search. The app keeps up to eight locations of at most 5,000 rows each while exploring. A restored report is marked “Previous scan”. Rescan for current sizes. |
| Uninstaller | The scanner worker reads bundle identifiers once. Missing or unreadable related data gets a distinct explanation. Running app checks use both the bundle path and identifier. |
| Startup Items and Privacy Dashboard | Reveal items in Finder or open the relevant macOS settings. Privacy results stay in memory only while viewing the dashboard. Refresh replaces the active tab’s results. |
| Storage Time Machine | Choose Folder is directly visible. Equal-size changes have a stable ordering. Scheduling runs off the UI thread. |
| Battery Detective | Switching periods cancels obsolete work. Last night’s report is reused until refresh or leaving the screen. A timestamp alone cannot count as a sleep request. |
| Cloud Cleanup and Cloud Accounts | Synced drives load on demand. Missing drives disable scanning. Direct account search shows hidden selections. The delete review includes every selected path. iCloud download removal and remote deletion remain separate. |
| Protection | XProtect status loads when the page opens. The Downloads watcher coalesces follow-up scans without polling. The background monitor checks eligible writes after they occur. It cannot prevent execution. Match review is separate from cleanup controls. |
| App & CLI Updates | Search and source filters show hidden selections. Rechecking preserves choices only when both versions still match. Cancel stops after the current check. Installs require a separate review. Schedule opens with the saved enablement. Rollback discovery runs off the UI thread. |
| System Monitor | CPU history stays bounded to 60 samples. Sampling pauses when the page is inactive. Missing disk data no longer triggers a full-disk warning. |

## Verification

Native SwiftUI previews covered every destination at 990 × 700 using sample rows and initial loading states. The minimum-size pass caught a clipped final sidebar entry. Native tests use disposable folders, simulated provider responses and injected update checks. The integration test exercises file events and worker shutdown. Run `make check` for those tests, Rust checks and branding validation.

The live update preview checked Homebrew, global npm and five signed feeds. It found 68 available changes in this run. No updates were installed. Cloud sign-in, deletion on a live provider, changes to login agents, real Docker removal, and rolling back an installed app still need a disposable test account. The local package uses ad hoc signing. See the [release checklist](release.md) for distribution steps.

## Local measurements

An optimized build ran 11 iterations on 1,024 sparse files, half 55 MB and half 110 MB. The median time for a 50 MB scan and result preparation was **32.28 ms**. Raising the threshold to 100 MB and preparing 512 rows took **0.68 ms**. A second run of the checked-in benchmark measured **12.66 ms** and **0.30 ms** respectively. The timing ends before SwiftUI draws the list. Run from the repository root on an APFS volume.

```sh
make all
mkdir -p build/bench
cp "build/Lightning McClean.app/Contents/MacOS/scanner" build/bench/scanner
swiftc -Osize -whole-module-optimization -D TESTING -o build/bench/timing ui/*.swift tests/Timing.swift
build/bench/timing
```

Each background run included the menu host, a fixture monitor, a snapshot of 16,384 files, and 1,920 harmless script writes over 60 seconds. The first two runs omit network checks for comparability. The third adds the packaged update helper in report-only mode.

| Measurement | Original redesign | Audited build | Audited build with live checks |
| --- | ---: | ---: | ---: |
| Idle menu and monitor RSS, sum of medians | 88.3 MiB | 89.0 MiB | 88.5 MiB |
| Median combined RSS during writes | 120.1 MiB | 121.3 MiB | 120.6 MiB |
| Sampled peak including child processes | 120.9 MiB | 121.7 MiB | 409.0 MiB |
| Combined RSS after settling | 89.3 MiB | 90.1 MiB | 89.6 MiB |
| Child CPU time including the sampler | 2.68 s | 3.39 s | 18.71 s |
| Reported drops, skips and errors | 0 | 0 | 0 |

The two offline runs show a slight increase in measured resources. Each configuration ran once, with other development work on the machine. Treat small differences cautiously. The monitor and menu host are separate from the main window. Summed RSS can count shared pages more than once. External tools contribute to the live peak. Events can be coalesced or repeated, so counts cannot establish unique coverage. The background runs preceded the last sidebar, filter and review refinements.

```sh
make bench-helper
python3 scripts/background_benchmark.py --seconds 60
python3 scripts/background_benchmark.py --seconds 60 --live-check
```
