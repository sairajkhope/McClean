"""Sustained, isolated macOS background benchmark. No login registration or installs."""

import argparse
import ctypes
import json
import resource
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

BASE = Path(__file__).resolve().parents[1]


LIBC = ctypes.CDLL(None)


def footprint(pid):
    # Darwin rusage_info_v0: two UUID words, seven counters, then physical footprint.
    info = (ctypes.c_uint64 * 12)()
    if LIBC.proc_pid_rusage(pid, 0, ctypes.byref(info)) != 0:
        return None
    return info[9] // 1024


def sample(jobs, profile=None):
    # Sample descendants including the short-lived scanner and package managers.
    rows = subprocess.check_output(
        ["/bin/ps", "-axo", "pid=,ppid=,rss=,time=,comm="], text=True
    )
    processes = {}
    for line in rows.splitlines():
        pid, ppid, rss, clock, command = line.split(maxsplit=4)
        processes[int(pid)] = (int(ppid), int(rss), clock, Path(command).name)
    result = {}
    for key, p in jobs.items():
        if p.poll() is not None:
            continue
        family = {p.pid}
        while True:
            children = {
                pid for pid, (parent, _, _, _) in processes.items() if parent in family
            }
            if children <= family:
                break
            family.update(children)
        if p.pid in processes:
            if profile is not None:
                for pid in family:
                    name = key if pid == p.pid else key + "/" + processes[pid][3]
                    profile.setdefault(name, []).append(
                        (processes[pid][1], footprint(pid))
                    )
            minutes, seconds = processes[p.pid][2].split(":")
            result[key] = (
                sum(processes[i][1] for i in family),
                60 * int(minutes) + float(seconds),
            )
    return result


def run(args, work):
    binaries = args.app.resolve() / "Contents/MacOS"
    # History.capture resolves its sibling scanner. Stage both in the temporary
    # workspace to avoid overwriting files alongside a supplied old build.
    helper = work / "bench"
    shutil.copy2(args.helper.resolve(), helper)
    shutil.copy2(binaries / "scanner", work / "scanner")
    watch = work / "watch"
    (watch / "out").mkdir(parents=True)
    status = watch / "out/monitor.json"
    tree = work / "storage"
    tree.mkdir()
    for i in range(64):
        folder = tree / str(i)
        folder.mkdir()
        for j in range(256):
            (folder / str(j)).write_bytes(b"x" * 4096)
    history = work / "history.json"
    jobs = {}
    samples = []
    profiles = []

    def launch(key, command):
        jobs[key] = subprocess.Popen(
            command,
            stdout=subprocess.PIPE if key == "updates" else subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
        )

    def collect():
        detail = {}
        row = sample(jobs, detail)
        profiles.append(detail)
        if not {"menu", "monitor"} <= row.keys():
            raise RuntimeError("Companion or monitor stopped")
        samples.append(row)

    try:
        menu = (
            binaries.parent / "Helpers/LightningMenu.app/Contents/MacOS/LightningMenu"
        )
        launch("menu", [helper] if args.legacy_menu else [menu, "--fixture"])
        launch("monitor", [binaries / "file-monitor", "--fixture", watch])
        time.sleep(3)
        if not status.exists():
            raise RuntimeError("Monitor failed to start")
        for _ in range(21):
            collect()
            time.sleep(1)
        idle = samples[:]
        before = resource.getrusage(resource.RUSAGE_CHILDREN)
        launch("history", [helper, tree, history])
        if args.live_check:
            launch("updates", [binaries / "daily-updates", "--preview"])
        start = time.monotonic()
        for sec in range(args.seconds):
            for j in range(32):
                (watch / f"{sec}-{j}.sh").write_text("echo harmless\n")
            for step in range(args.hz):
                collect()
                time.sleep(
                    max(0, start + sec + (step + 1) / args.hz - time.monotonic())
                )
        expected = args.seconds * 32
        while time.monotonic() - start < args.seconds + 60:
            report = json.loads(status.read_text())
            if report["scanned"] >= expected and all(
                p.poll() is not None
                for k, p in jobs.items()
                if k not in ("menu", "monitor")
            ):
                break
            collect()
            time.sleep(0.3)
        assert all(
            p.poll() == 0 for k, p in jobs.items() if k not in ("menu", "monitor")
        )
        assert json.loads(history.read_text())[0]["summary"]["visited"] == 16448
        elapsed = time.monotonic() - start
        active = samples[len(idle) :]

        def total(row, column):
            values = [pair[column] for group in row.values() for pair in group]
            return None if None in values else sum(values)

        def summary(records):
            result = {}
            for column, key in enumerate(("rss", "footprint")):
                # Short-lived children can exit between ps and proc_pid_rusage.
                valid = [row for row in records if total(row, column) is not None]
                if not valid:
                    continue
                values = [total(row, column) for row in valid]
                peak = valid[values.index(max(values))]
                result[key] = {
                    "missing_samples": len(records) - len(valid),
                    "median_KiB": statistics.median(values),
                    "peak_KiB": max(values),
                    "at_peak_KiB": {
                        name: sum(p[column] for p in group)
                        for name, group in peak.items()
                    },
                    "component_peaks_KiB": {
                        name: max(
                            sum(p[column] for p in row.get(name, [])) for row in valid
                        )
                        for name in sorted(set().union(*valid))
                    },
                }
            return result

        output = {
            "active_hz": args.hz,
            "idle": summary(profiles[: len(idle)]),
            "active": summary(profiles[len(idle) :]),
            "seconds": args.seconds,
            "elapsed_with_drain": round(elapsed, 2),
            "writes": expected,
            "live_check": args.live_check,
            "idle_median_rss_KiB": {
                k: statistics.median(s[k][0] for s in idle) for k in idle[0]
            },
            "idle_cpu_seconds": {
                k: round(idle[-1][k][1] - idle[0][k][1], 2) for k in idle[0]
            },
            "sampled_peak_rss_KiB": max(
                sum(t[0] for t in row.values()) for row in active
            ),
            "sampled_median_rss_KiB": statistics.median(
                sum(t[0] for t in row.values()) for row in active
            ),
            "monitor_final_rss_KiB": active[-1]["monitor"][0],
            **{k: report[k] for k in ["scanned", "dropped", "skipped", "errors"]},
        }
        if args.live_check:
            note = jobs["updates"].stdout.read().decode()
            if not note.startswith("Report only"):
                raise RuntimeError("Update preview missing")
            output["update_preview"] = note.strip()
        time.sleep(8)
        settled = sample(jobs)
        output["settled_rss_KiB"] = {k: v[0] for k, v in settled.items()}
        if "monitor" not in settled or "menu" not in settled:
            raise RuntimeError("Background service stopped")
    finally:
        for p in jobs.values():
            if p.poll() is None:
                p.terminate()
            p.wait(timeout=10)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    output["child_cpu_seconds_including_sampler"] = round(
        (after.ru_utime + after.ru_stime) - (before.ru_utime + before.ru_stime), 2
    )
    print(json.dumps(output, indent=2))
    if report["scanned"] < expected or any(
        report[k] for k in ("errors", "dropped", "skipped")
    ):
        raise RuntimeError("Incomplete workload")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--legacy-menu",
        action="store_true",
        help="Use --helper as the pre-0.4.4 menu host",
    )
    parser.add_argument("--helper", type=Path, default=BASE / "build/bench/bench")
    parser.add_argument("--hz", type=int, choices=range(1, 11), default=1)
    parser.add_argument("--seconds", type=int, default=180)
    parser.add_argument(
        "--app", type=Path, default=BASE / "build/Lightning McClean.app"
    )
    parser.add_argument(
        "--live-check",
        action="store_true",
        help="Also check live Homebrew, npm and signed app feeds in preview mode",
    )
    args = parser.parse_args()
    if args.seconds < 10:
        parser.error("Use at least 10 seconds")
    with tempfile.TemporaryDirectory(dir=BASE / "build") as tmp:
        run(args, Path(tmp))
