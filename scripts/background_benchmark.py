"""Sustained, isolated macOS background benchmark. No login registration or installs."""

import argparse
import json
import resource
import shutil
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

BASE = Path(__file__).resolve().parents[1]


def sample(jobs):
    # Sample descendants including the short-lived scanner and package managers.
    rows = subprocess.check_output(
        ["/bin/ps", "-axo", "pid=,ppid=,rss=,time="], text=True
    )
    processes = {}
    for line in rows.splitlines():
        pid, ppid, rss, clock = line.split()
        processes[int(pid)] = (int(ppid), int(rss), clock)
    result = {}
    for key, p in jobs.items():
        if p.poll() is not None:
            continue
        family = {p.pid}
        while True:
            children = {
                pid for pid, (parent, _, _) in processes.items() if parent in family
            }
            if children <= family:
                break
            family.update(children)
        if p.pid in processes:
            minutes, seconds = processes[p.pid][2].split(":")
            result[key] = (
                sum(processes[i][1] for i in family),
                60 * int(minutes) + float(seconds),
            )
    return result


def run(args, work):
    binaries = args.app.resolve() / "Contents/MacOS"
    helper = BASE / "build/bench/bench"
    shutil.copy2(binaries / "scanner", helper.parent / "scanner")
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

    def launch(key, command):
        jobs[key] = subprocess.Popen(
            command,
            stdout=subprocess.PIPE if key == "updates" else subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            stdin=subprocess.DEVNULL,
        )

    def collect():
        row = sample(jobs)
        if not {"menu", "monitor"} <= row.keys():
            raise RuntimeError("Companion or monitor stopped")
        samples.append(row)

    try:
        launch("menu", [helper])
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
            collect()
            time.sleep(max(0, start + sec + 1 - time.monotonic()))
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
        output = {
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
    parser.add_argument("--seconds", type=int, default=180)
    parser.add_argument("--app", type=Path, default=BASE / "build/McClean.app")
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
