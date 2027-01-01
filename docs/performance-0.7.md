# Lightning McClean 0.7.0 benchmarks

We ran the arm64 release CLI on an Apple M3 Max with 64 GiB of memory and macOS 27.2.1 on January 1, 2027. The [measurement file](performance-0.7.json) contains per-run CLI measurements and aggregate desktop, storage and background results.

## Desktop comparison

We scanned one local APFS folder containing 16 generated projects in Space Explorer and Space Lens. McClean displayed 268.4 MB and 65,664 entries with no skips. CleanMyMac displayed 268 MB and 65K items. The generator wrote 268,435,456 logical bytes. We left both results windows open and sampled their main processes simultaneously every second for 21 samples.

| Main process | Median RSS | Median physical footprint | CPU time over 20 seconds |
| --- | ---: | ---: | ---: |
| Lightning McClean 0.7.0 | 127.0 MiB | 49.7 MiB | 0.00 s |
| CleanMyMac 5.8.0 | 367.1 MiB | 254.5 MiB | 0.33 s |

McClean used 65% less resident memory and 80% less physical footprint in this run. CPU time is the change in the process counter at the precision reported by `ps`. Window state, foreground activity, caches, host OS and memory pressure can affect results. These measurements exclude helpers and peak use during scanning. They do not compare overall product performance, scan speed, recovered space or malware detection rates.

## Incremental Space Explorer

After one warm-up we measured nine pairs of full scans and unchanged refreshes with the native harness and release scanner. A full scan visited 65,664 entries in a median **83.53 ms**. A refresh visited 16 entries and reused all 16 folders in **29.79 ms**. This measures a warm, unchanged folder eligible for reuse. The harness checks the measured rows for agreement. The CLI always walks the folder afresh.

## Background activity

| Process group | Median RSS | Sampled peak RSS | Median footprint | Sampled peak footprint |
| --- | ---: | ---: | ---: | ---: |
| Menu closed, focused file monitor waiting | 74.6 MiB | 74.8 MiB | 14.9 MiB | 15.1 MiB |
| Writes, snapshot and online update preview | 104.8 MiB | 284.6 MiB | 43.8 MiB | 178.4 MiB |

The menu host ran in fixture mode and the monitor watched a generated folder. We sampled 21 times at one-second intervals, then started a storage snapshot and report-only update check. The harness wrote 32 harmless shell files each second for 60 seconds and sampled the process group at 5 Hz. No login job was registered or update installed.

The monitor counted 1,923 scans for 1,920 writes with no reported errors, drops or skips. Multiple events can describe one file. Counts cannot establish coverage of every file. The external npm process contributed 172.0 MiB at peak group RSS. Two active footprint samples were incomplete and omitted. Short-lived subprocesses can fall between samples. Results depend on installed packages, provider latency and other activity. The all-file monitor and optional ClamAV engine were outside this workload.

## Headless CLI

The standalone Rust binary was **1,477,840 bytes** (1.41 MiB). Its direct dynamic dependencies were libSystem and libiconv. Commands can load system frameworks on demand or call external tools.

| Command | Median elapsed time | Median peak RSS | Highest peak RSS |
| --- | ---: | ---: | ---: |
| `doctor` | 9.28 ms | 2.44 MiB | 2.44 MiB |
| `space` | 70.18 ms | 3.81 MiB | 3.89 MiB |
| `search --query src/part- --limit 25` | 193.61 ms | 2.75 MiB | 2.77 MiB |
| `clean --developer … --dry-run` | 59.86 ms | 4.00 MiB | 4.09 MiB |
| `smart --all` | 316.47 ms | 29.38 MiB | 31.36 MiB |

Each row includes startup and JSON output. We timed seven fresh processes per command after a warm-up, shuffling the order each round. Elapsed time includes the Python subprocess and `/usr/bin/time -l` launch overhead. RSS is the maximum resident set size of each CLI invocation, using 1 MiB = 1,048,576 bytes. These figures do not sum subprocesses or include the desktop app, a standing monitor, provider checks or optional ClamAV.

## Workloads

- Space, search and cleanup shared 16 generated projects with 65,536 data files, 48 empty marker files, 80 directories below the root and 256 MiB of data. Search returned 25 matches from 16,384. Preview found 32 generated folders totaling 128 MiB. No files went to Trash.
- Smart Scan used a separate synthetic home with empty cleanup directories and 512 files in Downloads, 4 KiB each. The scan found 256 duplicate groups and visited all 512 files with 522 local rules and zero reported protection skips. Sleep assertions came from the test Mac. Update checks were disabled. Smart Scan had a smaller input and performed different work from the project commands.
- Doctor checked capabilities under a temporary home. It correctly reported that the test home could not perform real account Trash moves.

These are short local measurements with warm filesystem caches. Rule sets, directory structure and background load can change the results. The [earlier desktop comparison](performance-0.6.md) used different binaries and workloads.

## Reproduce

From the repository root on macOS with local XProtect rules available, run the CLI benchmark

```sh
make cli
python3 scripts/workflow_benchmark.py
```

The script checks counts and sizes, prints aggregate statistics and removes its temporary files. See the [recorded samples](performance-0.7.json).

## Desktop and background reproduction

Use a fresh folder for each run. From the source checkout, build the native test harness and generate a folder for both apps.

```sh
make check bench-helper
python3 -c 'from scripts.benchmark import BASE, generate; generate(BASE / "build" / "BenchProjects")'
MCCLEAN_INDEX_BENCH_FOLDER="$PWD/build/BenchProjects" build/tests/native
```

Open the generated folder in McClean Space Explorer and CleanMyMac Space Lens and run a full scan in each. Keep both results open, identify the two main process IDs in Activity Monitor and substitute them in `python3 scripts/desktop_memory.py PID_A PID_B`. The script uses `ps` for RSS and CPU time and Darwin process accounting for physical footprint.

Run the background test separately. The following command contacts registries and supported app publishers. Omit `--live-check` for a different, offline workload. Review the output for private details before sharing it.

```sh
python3 scripts/background_benchmark.py --seconds 60 --hz 5 --live-check
```
