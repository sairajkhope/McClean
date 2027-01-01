"""Read-only timing of agent commands on generated data. Emits aggregate JSON."""

import json
import os
import random
import statistics
import tempfile
from pathlib import Path

from benchmark import BASE, BLOCK, PAYLOAD, PER_GROUP, PROJECTS, generate, measure


def run(root):
    cli = BASE / "target/release/mcclean"
    env = dict(os.environ, HOME=str(root.parent), LC_ALL="C")
    commands = {
        "space": (["space"], PROJECTS, PAYLOAD),
        "search": (
            ["search", "--query", "src/part-", "--limit", "25"],
            PROJECTS * PER_GROUP,
            PROJECTS * PER_GROUP * BLOCK,
        ),
        "large": (
            ["large", "--min-bytes", str(BLOCK), "--limit", "25"],
            PROJECTS * PER_GROUP * 4,
            PAYLOAD,
        ),
    }
    runs = {key: [] for key in commands}
    order = list(commands)
    rng = random.Random(42)
    for iteration in range(8):
        rng.shuffle(order)
        for name in order:
            args, count, size = commands[name]
            metrics, out = measure([cli, *args, root, "--json"], env)
            report = json.loads(out)
            assert report["ok"] and report["schema_version"] == 1
            assert report["matched"] == count, (name, report["matched"])
            assert report["matched_bytes"] == size, (name, report["matched_bytes"])
            assert report["returned"] == min(count, 25)
            assert report["skipped"] == 0, (name, report["skipped"])
            if iteration:
                runs[name].append(metrics)
    return {
        key: {
            "median_wall_ms": statistics.median(r["ms"] for r in samples),
            "median_peak_rss_bytes": statistics.median(r["max_rss"] for r in samples),
            "runs": samples,
        }
        for key, samples in runs.items()
    }


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir=BASE / "build") as tmp:
        folder = Path(tmp) / "Example projects"
        generate(folder)
        print(json.dumps(run(folder), indent=2))
