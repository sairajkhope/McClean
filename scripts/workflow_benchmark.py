"""Measure CLI workflows on generated data only. Requires a macOS release build."""

import json
import os
import platform
import random
import statistics
import subprocess
import tempfile
from pathlib import Path

from benchmark import BASE, PAYLOAD, PROJECTS, generate, measure


def run(home, cli):
    projects = home / "Projects"
    generate(projects)
    downloads = home / "Downloads"
    downloads.mkdir()
    for number in range(256):
        data = number.to_bytes(4, "little") * 1024
        for extension in ("txt", "dat"):
            (downloads / f"file-{number}.{extension}").write_bytes(data)
    for subpath in ["Caches", "Logs", "Developer/Xcode/DerivedData",
                    "Developer/Xcode/iOS DeviceSupport"]:
        (home / "Library" / subpath).mkdir(parents=True)
    commands = {
        "doctor": ["doctor"],
        "space": ["space", projects],
        "search": ["search", projects, "--query", "src/part-", "--limit", "25"],
        "clean": ["clean", "--developer", projects, "--dry-run"],
        "smart_all": ["smart", "--all"],
    }
    env = dict(os.environ, HOME=str(home), LC_ALL="C")
    samples = {key: [] for key in commands}
    summaries = {}
    order = list(commands)
    rng = random.Random(42)
    for iteration in range(8):
        rng.shuffle(order)
        for name in order:
            stats, data = measure([cli, *commands[name], "--json"], env)
            r = json.loads(data)
            assert r["ok"] and r["schema_version"] == 1
            if name == "smart_all":
                stages = r["stages"]
                assert stages["duplicates"]["groups"] == 256
                assert stages["protection"]["visited"] == 512
                assert stages["updates"]["status"] == "disabled"
                assert not r["paths"]
                summaries["smart_all"] = {
                    k: stages["protection"][k] for k in ("signatures", "visited", "skipped")
                }
            elif name == "clean":
                assert r["mode"] == "dry-run" and r["matched_bytes"] == PAYLOAD // 2
                assert r["matched"] == PROJECTS * 2
            elif name == "space":
                assert r["matched"] == PROJECTS and r["matched_bytes"] == PAYLOAD
            elif name == "search":
                assert r["returned"] == 25 and r["matched_bytes"] == PAYLOAD // 4
            if iteration:
                samples[name].append(stats)
    for name, rows in samples.items():
        summaries.setdefault(name, {}).update(
            median_wall_ms=statistics.median(row["ms"] for row in rows),
            median_peak_rss_bytes=statistics.median(row["max_rss"] for row in rows),
            runs=rows,
        )
    return {
        "version": subprocess.check_output([cli, "--version"], text=True).strip(),
        "binary_bytes": cli.stat().st_size,
        "machine": platform.machine(),
        "macos": platform.mac_ver()[0],
        "workflows": summaries,
    }


if __name__ == "__main__":
    cli = BASE / "target/release/mcclean"
    with tempfile.TemporaryDirectory(dir=BASE / "build") as temporary:
        print(json.dumps(run(Path(temporary), cli), indent=2))
