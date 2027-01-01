# Lightning McClean 0.4.4 memory profile

December 25, 2026 · Apple M3 Max · 64 GiB · macOS 27.2.1 · arm64

## Desktop comparison with CleanMyMac 5.8.0

Both results windows showed the same generated folder. The 16 projects contained
65,536 payload files of 4 KiB plus 48 empty marker files. The expected logical
size was 268,435,456 bytes. Nothing was selected for removal.

| Main app with results displayed | Lightning McClean | CleanMyMac |
| --- | ---: | ---: |
| Reported folder size | 268.4 MB | 268 MB |
| Median resident set size (RSS) | 134.5 MiB | 366.4 MiB |
| Median physical footprint | 65.0 MiB | 259.1 MiB |
| CPU time over 20 seconds | 0.00 s | 0.79 s |
| Bundle files on disk | 9.14 MiB | 521.35 MiB |

Lightning McClean used **63% less main-process RSS** and **75% less physical
footprint** in this sample. The installed CleanMyMac version changed since the
[previous comparison](benchmark.md). Its results are reported separately here.
The size calculation excludes symbolic links. The app bundles ship different
components and architectures.

We took 21 simultaneous samples one second apart after both scans finished.
The CPU column is the change in process CPU time at 0.01 s resolution. Background
helpers are excluded from both columns. The CleanMyMac menu process separately
showed 93.5 MiB RSS and 28.4 MiB footprint. Its two existing HealthMonitor
processes showed 343.9 and 472.6 MiB RSS. Their workloads were uncontrolled.
The desktop comparison does not measure total product memory or protection quality.

Space Explorer reported 0.32, 0.08 and 0.08 seconds with 65,664 checked
and zero skips. The automation session reset during Space Lens timing. We
verified the final result and path after reconnecting. There is no reliable
head-to-head timing for this run.

## Where the memory went

RSS includes shared and file-backed mappings. Adding process RSS can count a
shared page more than once. The macOS physical footprint counter gives another
view of memory charged to a process. The two measures are reported separately.

The original 0.4.3 idle menu harness accounted for 81.5 MiB RSS. A separate
`vmmap -summary` sample attributed 16.7 MiB of physical footprint to that
process and about 5.7 MiB of allocated heap. The idle monitor added about
7 MiB RSS. During sustained writes, a separate Rust scanner reused compiled
rules for approximately 28 MiB RSS. It exits after six quiet seconds.

The live update checker runs external commands sequentially. On the first
matched baseline run, the highest combined RSS sample was made up of these
processes.

| Process at peak | Before | After |
| --- | ---: | ---: |
| Menu host | 81.5 MiB | 65.0 MiB |
| File monitor | 7.5 MiB | 7.5 MiB |
| Rust scanner | 27.8 MiB | 28.2 MiB |
| Update helper | 8.9 MiB | 8.9 MiB |
| npm outdated | 178.1 MiB | 145.1 MiB |
| **Combined** | **303.8 MiB** | **254.7 MiB** |

Homebrew's Ruby process peaked separately near 100 MiB. It had already exited
at the combined peak. Testing Ruby garbage collection settings showed little
benefit, so Homebrew uses its normal configuration. Five npm configurations
returned byte-identical output on this Mac. The checker now limits registry
concurrency to two sockets per origin and sets Node's young-generation
semi-space size to 2 MiB for the read-only npm command. This leaves overall
heap growth available for larger installations. Install commands are unchanged.

## Idle behavior and tradeoffs

With the menu enabled, closing an idle main window hands the status item to a
small AppKit host. The host draws the same bolt and instantiates the existing
SwiftUI companion only on demand. Opening the app again retires the helper.
The desktop process stays available when it owns active work, a Downloads
watch, pending review or loaded cloud and update results. Scheduled agents and
the separate file monitor continue independently.

We verified the main app exited on window close, the status helper remained
at 68.3 MiB RSS, and reopening the app removed the helper. We restored the
original menu setting. A separate instrumented popover test measured the host
alone at 66.1 MiB RSS before its first click and 96.2 MiB four seconds after
dismissal. Its footprint settled to 27.5 MiB. The first display briefly sampled
about 300 MiB of physical footprint. The popover and view models are released
on dismissal, but loaded UI frameworks can stay resident. The idle figures
below describe a freshly started menu. Reopening the desktop requires launching
the main app. The helper adds about 0.58 MiB to the installed bundle.

## Background runs

Each pass used the same 21 idle observations, a 16,384-file storage snapshot,
a monitor watching 1,920 harmless script writes over 60 seconds, and live
report-only Homebrew, npm and signed feed checks. We sampled the process
tree five times per second during writes. The prior 409 MiB measurement used
one sample per second at a different time. Peaks vary with cache and network
state. We cannot attribute that earlier peak to a specific process from its
aggregate alone.

| MiB | 0.4.3 first | 0.4.4 first | 0.4.3 repeat | 0.4.4 repeat |
| --- | ---: | ---: | ---: | ---: |
| Idle RSS | 88.4 | 72.1 | 88.0 | 74.7 |
| Idle physical footprint | 18.6 | 14.7 | 18.2 | 15.1 |
| Median active RSS | 118.0 | 102.0 | 115.5 | 104.6 |
| Peak active RSS | 303.8 | 254.7 | 309.1 | 241.7 |
| RSS after settling | 87.4 | 73.0 | 87.0 | 75.6 |
| Peak active footprint | Unavailable | 160.1 | 196.3 | 181.5 |

All four checks found 56 formulae, three casks, eight npm updates and one
standalone app update. No packages were installed. All four runs reported zero
drops, skips and errors. The first baseline omitted the active physical peak
when a short-lived child disappeared. The updated sampler counts incomplete
physical samples separately and retains the corresponding RSS observations.

Including the five-per-second sampler, aggregate child CPU time was 25.56 and
24.95 seconds before the changes, then 25.85 and 26.53 seconds with the new
build. The runs show lower sampled memory with slightly higher aggregate CPU
time. The sampler itself starts hundreds of short-lived processes.

The 0.4.3 menu is the original SwiftUI benchmark harness. The 0.4.4 runs use
the packaged status host in fixture mode, which disables launching the desktop.
All runs use a temporary folder for the file monitor. The monitor reports
operations and can receive repeated events for one path. Zero reported errors
does not establish unique coverage. Physical footprint samples exclude any
instant when a process exited between enumeration and reading its counters.
Short spikes can fall between observations. Development work also occurred on
this Mac during testing. These local measurements are not memory ceilings.

## Reproduction

```sh
make bench-helper
python3 scripts/background_benchmark.py --seconds 60 --hz 5 --live-check
```

The live check contacts registries and supported app feeds. Omit
`--live-check` to stay offline. For the old baseline supply the saved 0.4.3
bundle with `--app`, plus `--legacy-menu --helper PATH_TO_OLD_BENCH`. The harness stages the scanner and benchmark helper together in a temporary directory.

For the desktop test use `generate` in [benchmark.py](../scripts/benchmark.py)
to create a fresh project folder. Select it in both Space Explorer and Space
Lens. After both results appear, run `python3 scripts/desktop_memory.py PID_A PID_B`
with their main process IDs. The script only reads counters.
