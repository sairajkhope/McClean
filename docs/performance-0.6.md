# Lightning McClean 0.6.0 benchmarks

December 31, 2026 · Apple M3 Max · 64 GiB · macOS 27.2.1 · arm64

We compared the release candidate with CleanMyMac 5.8.0 on the same Mac. We also timed McClean rescans, tested its background jobs and measured the standalone Rust CLI. The companion file `performance-0.6.json` contains aggregate measurements and individual CLI samples. All figures are from one machine.

## Desktop comparison

Space Explorer and Space Lens each scanned the same 16 generated projects. Each project contained four directories of 1,024 files of 4 KiB each, plus three empty markers. The fixture totaled 268,435,456 logical bytes. McClean checked 65,664 entries and skipped zero. Both apps displayed the expected size after rounding.

| Main process with full results open | Displayed | Median RSS | Median physical footprint | CPU time over 20 s |
| --- | ---: | ---: | ---: | ---: |
| Lightning McClean 0.6.0 · Space Explorer | 268.4 MB | 138.5 MiB | 63.6 MiB | 0.02 s |
| CleanMyMac 5.8.0 · Space Lens | 268 MB | 353.2 MiB | 251.0 MiB | 0.34 s |

McClean used **61% less resident memory** and **75% less physical footprint** in this results-window comparison. We took 21 simultaneous samples at one-second intervals after both full scans finished. CPU is the change in cumulative process time at 0.01 s resolution. RSS includes shared and file-backed pages. Physical footprint uses the macOS process resource counter.

Only main processes are included. Window visibility, other activity and caches can affect the measurements. This comparison cannot establish whole-product memory, peak use during scanning, scan speed, detection quality, feature equivalence or space reclaimed. The desktop test did not run either product’s entire maintenance suite.

## Incremental Space Explorer

| McClean operation | Visits | Folders reused | Median wall time |
| --- | ---: | ---: | ---: |
| Forced full scan | 65,664 | 0 | 70.31 ms |
| Unchanged refresh | 16 | 16 | 28.51 ms |

On this warm, unchanged APFS fixture, the refresh took **59% less time**. The native test harness used the release Rust scanner. One warm-up preceded nine full and refresh pairs. Timings include process startup, filesystem event handling and decoding. They exclude drawing the window. The test required equal ordered paths, sizes and verification tokens with zero skips. A separate run during compilation measured 133.72 ms full and 29.98 ms refresh. The table uses the run after the build and other workloads finished.

In the app we verified reuse, inspected a treemap tile, opened a project with 4,103 entries and returned to the original results. Native tests also checked nested edits, creation, renames, removal, cancellation and stale verification tokens. The index expires after two minutes. A small, busy or changed tree may require a complete walk. Reuse is limited to Space Explorer. A new CLI process always starts fresh.

## McClean background jobs

| Process group | Median RSS | Sampled peak RSS | Median footprint | Sampled peak footprint |
| --- | ---: | ---: | ---: | ---: |
| Closed menu and file monitor | 72.4 MiB | 75.3 MiB | 14.8 MiB | 15.5 MiB |
| File activity, snapshot and live update preview | 103.7 MiB | 276.9 MiB | 40.9 MiB | 172.0 MiB |

The packaged menu host ran in fixture mode with the popover closed. A temporary monitor watched generated files. After 21 idle samples at one-second intervals the harness wrote 32 harmless scripts per second for 60 seconds, captured a 16,384-file snapshot and checked package registries and eligible app feeds. It installed no updates and registered no login jobs. It did not use live cloud accounts, optional manual publisher checks, automatic quarantine, the MCP server or the separate Endpoint Security experiment.

The monitor reported 1,920 scans for 1,920 writes with zero skips, drops or errors. Event counts cannot prove unique file coverage. At five samples per second the highest combined RSS included **164.6 MiB from the external npm process**. Totals include descendants, can double-count shared pages and can miss brief peaks. Six physical footprint observations were incomplete as workers exited. RSS remained available. This is a separate McClean workload. Do not add these figures to either desktop row.

## Terminal and agent workloads

| Rust command | Matches | Rows returned | Median wall time | Median peak RSS |
| --- | ---: | ---: | ---: | ---: |
| `space` | 16 | 16 | 79.76 ms | 3.52 MiB |
| `search --query src/part-` | 16,384 | 25 | 232.54 ms | 2.50 MiB |
| `large --min-bytes 4096` | 65,536 | 25 | 237.26 ms | 2.50 MiB |

One warm-up preceded seven shuffled runs using the same generated folder and explicit JSON output. Each run verified match counts, logical bytes, returned rows and zero skips. Wall time includes startup and capturing output. Peak RSS uses macOS `/usr/bin/time -l`. The JSON fields `ms`, `max_rss` and `cpu` use milliseconds, bytes and seconds respectively.

We also alternated the 0.5.0 and 0.6.0 binaries for nine measured pairs per command. Median times were 75.28 vs 71.81 ms for space, 243.38 vs 249.29 ms for search, and 251.55 vs 237.58 ms for large files. We verified identical returned paths and sizes. Small differences vary across runs. The faster refresh above applies to the desktop index only.

An early 0.6.0 build loaded libarchive on every command. Resolving the system library on first eligible archive reduced median peak RSS for `space` from 7.28 to 3.56 MiB over nine alternating pairs with identical rows. Tests exercised compressed ZIP, TAR, malformed or unsupported inputs and time limits.

## Reproduction

Use a trusted local checkout on macOS, an otherwise idle system and a new folder name. The background command contacts registries and publishers in report-only mode.

```sh
make check bench-helper
python3 -c 'from scripts.benchmark import BASE, generate; generate(BASE / "build" / "BenchProjects")'
MCCLEAN_INDEX_BENCH_FOLDER="$PWD/build/BenchProjects" build/tests/native
PYTHONPATH=scripts python3 -c 'from cli_benchmark import BASE,run,json; print(json.dumps(run(BASE/"build"/"BenchProjects"), indent=2))'
python3 scripts/background_benchmark.py --seconds 60 --hz 5 --live-check
```

For the desktop comparison open the same generated folder in both apps, run a full scan in each and keep both results displayed. Use `python3 scripts/desktop_memory.py PID_A PID_B` with the two main process IDs. Remove identifiers, local paths and package details before sharing any raw logs.
