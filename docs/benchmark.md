# McClean 0.4.0 benchmarks

On this Mac, McClean used **51% less main-process resident memory** than the installed CleanMyMac 5.7.7 with the same project folder open in the results view. McClean and Mole both returned the exact logical byte count. Mole had the lowest median time when its analyzer cache was already populated.

This is a single-machine benchmark from December 23, 2026. The test machine was an Apple M3 Max with 64 GiB of RAM running macOS 27.2.1 on Apple silicon. The numbers describe a synthetic workload. They cannot establish malware detection quality, feature parity, whole-disk speed, real-world battery life or safety of automatic deletion.

## Desktop comparison

| App | Bundle file sizes | Median main-process RSS | CPU seconds over ~20 s | Reported folder total |
| --- | ---: | ---: | ---: | ---: |
| McClean 0.4.0 | 8.29 MiB | 130.4 MiB | 0.00 | 268.4 MB |
| CleanMyMac 5.7.7 | 515.90 MiB | 264.7 MiB | 0.31 | 268 MB |
| CleanMyMac X 4.15.15 | 269.02 MiB | 351.4 MiB | 0.00 | 268.4 MB |

CleanMyMac 5 was the installed release. It offered 5.8.0 during the test and was left unchanged. The [X release](https://macpaw.com/download/old-versions) ran from MacPaw’s mounted image. McClean was an arm64 release build. Bundle sizes sum regular files, excluding symbolic links. The on-disk allocation of McClean was 8.49 MiB. Packaging and supported architectures differ.

Space Explorer and both Space Lens versions scanned the same generated folder, with no removal. The expected 268,435,456 bytes round to all three results. After the scans, the apps remained open with results displayed. We sampled main process RSS and CPU time via ps 21 times about one second apart. CPU time is the end-to-start difference at 0.01 s resolution. RSS includes shared mappings. It varies with window visibility, graphics and background activity. The applications had different foreground states and permissions.

McClean’s opt-in menu bar and launch agents were off. CleanMyMac 5’s existing Menu and HealthMonitor processes showed median RSS of 96.6 and 360.2 MiB. CleanMyMac X’s temporary Menu and HealthMonitor processes showed 293.0 and 334.6 MiB. Those are separate observations. Adding RSS can double count shared pages. The [separate 0.4.1 background test](background.md) exercises the compatible services together. Its harness and workload differ from this desktop comparison.

### UI timing limits

The GUI driver first saw McClean’s results within 818, 700 and 683 ms of initiating Scan or Rescan. The app itself reported 0.42, 0.09 and 0.07 s of scanner time with zero skipped entries. For CleanMyMac 5, two repeat scans were still displaying progress at 2.30 and 1.39 s, with results visible by 5.78 and 5.17 s respectively. CleanMyMac X displayed results by 5.02 s. The timing intervals include automation, animations and observation gaps. CleanMyMac 5 used Action → Scan. McClean used its button. No precise GUI speed ratio can be inferred.

## Storage analysis from the command line

Each row shows seven measured runs following one warm-up. The order was shuffled with seed 42. The fixture contained 16 projects, 65,536 four-KiB payload files and 48 empty markers, for 256 MiB total. Each project had src, tests, node_modules and target directories. Files were written locally and dated 100 days in the past.

| Operation | Median wall time | Min–max | Median peak RSS | Median CPU |
| --- | ---: | ---: | ---: | ---: |
| McClean Space Explorer | 103.81 ms | 88.66–147.47 ms | 3.36 MiB | 0.35 s |
| McClean storage snapshot | 201.77 ms | 189.55–371.95 ms | 2.30 MiB | 0.18 s |
| Mole 1.77.0 analyze, empty app cache | 170.52 ms | 148.49–209.50 ms | 22.36 MiB | 0.53 s |
| Mole 1.77.0 analyze, reused app cache | 98.44 ms | 83.43–115.58 ms | 10.88 MiB | 0.02 s |

Space Explorer used up to four workers. The snapshot walker used one thread and about half the CPU time of Space Explorer, trading latency for lower resource use. The snapshot timing excludes the Swift history write. Mole’s fresh runs used a different empty home and cache directory per run. The repeated runs reused the warm-up cache. macOS filesystem caches remained warm for all tools. The packaged McClean scanner has no persistent size cache.

Wall time includes child startup and JSON output. Peak RSS and CPU come from macOS /usr/bin/time -l. CPU is user plus system time across threads and can exceed wall time. Peak RSS is the maximum reported for the invocation, not the sum of all concurrently active processes. These numbers exclude the main graphical application.

## Background file monitor

In a separate run, the packaged file monitor watched only a temporary folder. Across 21 idle samples one second apart, median RSS was 6.92 MiB and CPU time increased by less than the 0.01 s reporting resolution. After a burst of 512 harmless shell scripts, the monitor reported 512 scanned, zero skipped, zero dropped and zero errors in 3.17 s from the first write. The idle figure excludes the transient scanner process. A busy whole-disk watch could look very different. This measures event processing, not threat detection accuracy. Reproduce with `python3 scripts/monitor_benchmark.py` after building.

## Developer Cleanup

McClean identified all 16 Rust targets and 16 Node dependency folders, 128 MiB total, in a median 81.61 ms over seven runs. Its median peak RSS was 3.34 MiB. Mole’s three isolated purge dry runs each reported 16 Rust targets, 64 MiB total, in a median 36.86 s and 50.09 MiB peak RSS. Neither tool selected the source or test folders in the observed previews.

The fixture contains empty marker files and synthetic data, so a cautious tool may reject some directories. Mole’s shell workflow and safety checks differ from McClean’s read-only discovery. McClean separately revalidates items at removal time. The comparison does not time removal, establish a developer-cleanup speed ratio or prove that more candidates are better. In a preliminary run inside the repository, a Mole dry run exited with status 1 after reporting 15 items. The final CLI runs used an isolated temporary directory outside the repository. The initial run is excluded.

## Reproduce

Build McClean first. Supply a trusted path to the Mole 1.77.0 command. The script requires Python 3 and macOS. It generates temporary data and performs read-only analyses. The optional purge comparison uses only Mole’s dry-run mode.

```sh
make
python3 scripts/benchmark.py --mole "$(command -v mo)" --rounds 7 --purge --out build/results.json
```

Choose a new output filename for each run. To keep a new fixture for GUI comparison, append `--keep-fixture build/gui-benchmark` and select its Projects folder in each application. Keep optional services and permissions documented when comparing results. The [raw measurements](benchmark.json) include the CLI rounds, idle samples and UI timing bounds.

Before making wider performance claims, repeat on a lower-memory Mac, a deeper directory tree, a real project with local modifications, and a sustained file-write workload with background protection enabled.
