# Lightning McClean 0.5.0 benchmarks

December 31, 2026 · macOS 27.2.1 · Apple M3 Max · 64 GiB · arm64

This report covers a release candidate on one Mac. Each table measures a different workload. The accompanying `performance.json` contains measurements without local paths or package inventory.

## Desktop results with CleanMyMac 5

Both apps scanned the same 16 generated projects. Each project had four folders containing 1,024 files of 4 KiB apiece, plus three empty markers. The total was 268,435,456 logical bytes. Space Explorer reported 65,664 checked entries and zero skipped. Both displayed sizes agree with the fixture after rounding. Nothing was removed.

| Main process with results open | Displayed size | Median RSS | Median physical footprint | CPU time over 20 s |
| --- | ---: | ---: | ---: | ---: |
| Lightning McClean 0.5.0 · Space Explorer | 268.4 MB | 132.1 MiB | 50.3 MiB | 0.02 s |
| CleanMyMac 5.8.0 · Space Lens | 268 MB | 386.4 MiB | 273.4 MiB | 1.35 s |

After both scans finished, we sampled the main processes together 21 times, one second apart. RSS includes shared and file-backed pages. The physical footprint comes from macOS process resource counters. CPU is the change in cumulative process CPU time at 0.01 s resolution. Helpers are excluded on both sides. Window visibility, permissions, caches and other work can affect these values.

In this sample Lightning McClean used **66% less main-process RSS**. This comparison measures an open results screen. It cannot establish total product memory, peak usage during a scan, scan speed, protection quality or feature equivalence.

## Background services in Lightning McClean

| Process group | Median RSS | Sampled peak RSS | Median footprint | Sampled peak footprint |
| --- | ---: | ---: | ---: | ---: |
| Idle menu host and file monitor | 71.9 MiB | 74.5 MiB | 14.4 MiB | 15.2 MiB |
| Active with scanner, snapshot and update preview | 104.8 MiB | 258.8 MiB | 42.0 MiB | 157.4 MiB |

The packaged menu host ran in fixture mode with its popover closed. A temporary monitor watched generated files. After 21 idle samples at one-second intervals, the harness wrote 32 harmless scripts per second for 60 seconds, captured a 16,384-file storage snapshot and checked live package registries and eligible app feeds. The update job ran in report-only mode. The benchmark installed nothing and registered no login jobs.

At five samples per second the highest combined RSS included 145.6 MiB from the external `npm outdated` process. Totals include descendants and can double-count shared pages. Four physical footprint observations were incomplete because workers exited between reads. RSS was still available. Short peaks may be missed. The monitor reported 1,921 scan operations for 1,920 writes and zero errors, skips or drops. Repeated file events are possible. These counts cannot prove unique coverage. The desktop comparison and the background harness used separate process groups.

## Terminal and agent workloads

| Rust command on the project fixture | Matches | Rows returned | Median wall time | Median peak RSS |
| --- | ---: | ---: | ---: | ---: |
| `space` | 16 | 16 | 49.14 ms | 3.33 MiB |
| `search --query src/part-` | 16,384 | 25 | 151.62 ms | 2.50 MiB |
| `large --min-bytes 4096` | 65,536 | 25 | 152.45 ms | 2.52 MiB |

Each command used explicit JSON output. One warm-up preceded seven measured runs in shuffled order. The harness checked exact match counts, byte totals, returned rows and zero skips. Wall time includes process launch and output capture. Peak RSS comes from macOS `/usr/bin/time -l`. The JSON run fields `ms`, `max_rss` and `cpu` use milliseconds, bytes and seconds respectively. File system caches were warm. Pagination starts a new scan.

## Duplicate detection

| Synthetic input | 0.4.4 time | 0.5.0 time | 0.4.4 peak RSS | 0.5.0 peak RSS |
| --- | ---: | ---: | ---: | ---: |
| 256 × 1 MiB, common header | 41.74 ms | 8.88 ms | 3.83 MiB | 3.39 MiB |
| 4,096 pairs of 512-byte files | 135.25 ms | 80.78 ms | 15.47 MiB | 7.83 MiB |
| 8,192 distinct sizes | 30.68 ms | 29.47 ms | 15.53 MiB | 5.81 MiB |
| 256 × 1 MiB, distinct headers | 8.55 ms | 8.47 ms | 3.64 MiB | 3.36 MiB |

These are medians of nine alternating release CLI runs after one warm-up each. The baseline was the previous 0.4.4 workspace scanner. Both 1 MiB workloads had eight true pairs and 240 unique files. A tag occupied the last or first eight bytes. Distinct sizes ranged from 1 to 8,192 bytes. Both binaries returned the same complete rows, group hashes and identities with zero skips. For larger candidates, the scanner now samples the first and last 4 KiB to reject mismatches. Only full SHA-256 hashes establish a group. Small candidates need one hash during discovery.

## Filtering a completed report

For 32,768 in-memory project paths, the first search for `file-1` took **8.55 ms** including index creation, compared with **30.16 ms** for the previous localized path search. Narrowing to `file-12` took **0.395 ms** versus **30.60 ms**. These are medians over nine runs after one warm-up, with identical matched positions on this ASCII fixture. The test covers matching alone. It omits file traversal, view layout and rendering. The index uses up to 4 MiB for key bytes and offsets, with separate arrays for hits and display rows.

## Reproduction

From the 0.5.0 source tree on macOS, run the following. The live check contacts registries and app publishers. Omit `--live-check` for an offline background workload with different memory characteristics.

```sh
make bench-cli
make bench-search
cargo test --locked --release --test duplicate_perf -- --ignored --nocapture
make bench-helper
python3 scripts/background_benchmark.py --seconds 60 --hz 5 --live-check
```

Set `MCCLEAN_BASELINE` to an absolute path to an older scanner for the paired duplicate comparison. For the desktop test, create a fresh fixture and choose that same directory in both Space Explorer and Space Lens.

```sh
python3 -c 'from scripts.benchmark import BASE, generate; generate(BASE / "build" / "BenchProjects")'
```

Leave both results windows open, then run `python3 scripts/desktop_memory.py PID_A PID_B` with their main process IDs. The script reports counters keyed by PID. Remove identifiers before sharing.

## Earlier comparisons

On December 23, 2026, a separate test with the same project layout recorded median main-process RSS of 130.4 MiB for McClean 0.4.0, 264.7 MiB for CleanMyMac 5.7.7 and 351.4 MiB for CleanMyMac X 4.15.15. In the corresponding CLI test, McClean 0.4.0 Space Explorer took 103.81 ms. Mole 1.77.0 analyze took 170.52 ms with an empty application cache and 98.44 ms with a reused cache. Those earlier builds were measured together. Use those results only within that test.
