"""Reproducible, read-only McClean/Mole comparison on generated project data (macOS)."""

import argparse
import json
import os
import random
import re
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

BASE = Path(__file__).resolve().parents[1]
SCANNER = BASE / "build/Lightning McClean.app/Contents/MacOS/scanner"
PROJECTS = 16
PER_GROUP = 1024
BLOCK = 4096
PAYLOAD = BLOCK * PER_GROUP * 4 * PROJECTS


def generate(root):
    root.mkdir(parents=True, exist_ok=False)
    block = bytearray(BLOCK)
    for number in range(PROJECTS):
        project = root / f"project-{number:02d}"
        for group in ("src", "tests", "node_modules", "target"):
            directory = project / group
            directory.mkdir(parents=True)
            for i in range(PER_GROUP):
                block[:16] = f"{number:02d}-{group[:2]}-{i:05d}".encode().ljust(16)
                (directory / f"part-{i:04}.bin").write_bytes(block)
        for name in ["package.json", "Cargo.toml", "target/.rustc_info.json"]:
            (project / name).write_bytes(b"")
    # Set comparable modification dates without touching any other directory.
    timestamp = time.time() - 100 * 86400
    for folder, dirs, files in os.walk(root, topdown=False):
        for file in files:
            os.utime(Path(folder) / file, (timestamp, timestamp))
        os.utime(folder, (timestamp, timestamp))


def measure(command, env):
    start = time.perf_counter_ns()
    run = subprocess.run(
        ["/usr/bin/time", "-l", *command],
        cwd=env["HOME"],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        timeout=180,
        check=True,
    )
    elapsed = (time.perf_counter_ns() - start) / 1e6
    stats = run.stderr.decode()
    rss = int(re.search(r"(\d+)\s+maximum resident set size", stats)[1])
    cpu = re.search(r"([\d.]+) user\s+([\d.]+) sys", stats)
    return {
        "ms": round(elapsed, 2),
        "max_rss": rss,
        "cpu": round(float(cpu[1]) + float(cpu[2]), 3),
    }, run.stdout


def suite(root, mole, rounds, purge=False):
    env = os.environ.copy()
    home = root.parent
    config = home / ".config/mole"
    config.mkdir(parents=True, exist_ok=True)
    (config / "purge_paths").write_text(str(root) + "\n")
    env.update(
        HOME=str(home),
        XDG_CACHE_HOME=str(home / ".cache"),
        XDG_CONFIG_HOME=str(home / ".config"),
        LC_ALL="C",
        NO_COLOR="1",
        MO_NO_AUTO_UPDATE="1",
        MO_NO_UPDATE_CHECK="1",
    )
    commands = {
        "McClean snapshot": [SCANNER, "snapshot", root],
        "McClean Space Explorer": [SCANNER, "space", root],
        "Mole analyze cached": [mole, "analyze", "--json", root],
        "Mole analyze fresh": [mole, "analyze", "--json", root],
        "McClean Developer Cleanup": [SCANNER, "developer", root],
    }
    measurements = {label: [] for label in commands}
    labels = list(commands)
    rng = random.Random(42)
    for index in range(rounds + 1):
        rng.shuffle(labels)
        for label in labels:
            run_env = env.copy()
            if label == "Mole analyze fresh":
                cold = home / f"fresh-{index}"
                cold.mkdir()
                run_env.update(
                    HOME=str(cold),
                    XDG_CACHE_HOME=str(cold / ".cache"),
                    XDG_CONFIG_HOME=str(cold / ".config"),
                )
            m, raw = measure(commands[label], run_env)
            result = json.loads(raw)
            if "snapshot" in label:
                total = sum(result["entries"].values())
                assert result["skipped"] == 0 and len(result["entries"]) == PROJECTS
            elif label.startswith("Mole analyze"):
                total = result["total_size"]
                assert (
                    result["scan_status"] == "complete"
                    and len(result["entries"]) == PROJECTS
                )
            else:
                total = sum(entry["bytes"] for entry in result["items"])
                assert result["skipped"] == 0 and all(
                    item["complete"] for item in result["items"]
                )
                assert len(result["items"]) == PROJECTS * (
                    2 if "Developer" in label else 1
                )
            m["bytes"] = total
            assert total == (PAYLOAD // 2 if "Developer" in label else PAYLOAD)
            if index:
                measurements[label].append(m)
            print(index, label, m, flush=True)
    assert sum(f.stat().st_size for f in root.rglob("*") if f.is_file()) == PAYLOAD
    for label, rows in measurements.items():
        print(label, {key: statistics.median(r[key] for r in rows) for key in rows[0]})
    if purge:
        for iteration in range(3):
            try:
                m, raw = measure([mole, "purge", "--dry-run"], env)
                assert b"DRY RUN" in raw
                m["items"] = raw.count(b"[DRY RUN]")
                m["node_modules"] = raw.count(b"/node_modules,")
                m["targets"] = raw.count(b"/target,")
            except subprocess.CalledProcessError as failure:
                m = {"error": failure.returncode}
            measurements.setdefault("Mole purge preview", []).append(m)
            print("Purge preview", iteration, m, flush=True)
    assert sum(f.stat().st_size for f in root.rglob("*") if f.is_file()) == PAYLOAD
    return measurements


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--mole", type=Path, required=True, help="Path to the mo executable"
    )
    parser.add_argument("--rounds", type=int, default=7)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument(
        "--keep-fixture",
        type=Path,
        help="New directory to retain for manual graphical tests",
    )
    parser.add_argument(
        "--purge", action="store_true", help="Also run three slower Mole purge dry runs"
    )
    args = parser.parse_args()
    if not SCANNER.is_file() or not args.mole.is_file():
        parser.error("Build McClean with make and pass the path to mo")
    if args.rounds < 1 or args.out.exists():
        parser.error("Choose a positive round count and a new output file")
    with tempfile.TemporaryDirectory() as tmp:
        home = (args.keep_fixture or Path(tmp) / "isolated").resolve()
        home.mkdir(exist_ok=False)
        root = home / "Projects"
        generate(root)
        metrics = suite(root, args.mole.absolute(), args.rounds, args.purge)
        args.out.write_text(json.dumps(metrics, indent=2) + "\n")
