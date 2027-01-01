"""Measure a temporary McClean file monitor without registering any login jobs."""

import json
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

BASE = Path(__file__).resolve().parents[1]
MONITOR = BASE / "build/Lightning McClean.app/Contents/MacOS/file-monitor"


def sample(process):
    output = subprocess.check_output(
        ["ps", "-p", str(process.pid), "-o", "rss=,time="], text=True
    )
    rss, clock = output.split()
    minutes, seconds = clock.split(":")
    return int(rss), int(minutes) * 60 + float(seconds)


def benchmark():
    with tempfile.TemporaryDirectory(dir=BASE / "build") as tmp:
        root = Path(tmp)
        (root / "out").mkdir()
        status = root / "out/monitor.json"
        process = subprocess.Popen([MONITOR, "--fixture", root])
        try:
            for _ in range(50):
                if status.is_file():
                    break
                time.sleep(0.1)
            if not status.is_file():
                raise RuntimeError("Monitor didn't start")
            readings = [sample(process)]
            for _ in range(20):
                time.sleep(1)
                readings.append(sample(process))
            start = time.monotonic()
            for index in range(512):
                (root / f"test-{index}.sh").write_text(
                    'echo "McClean harmless fixture"\n'
                )
            while time.monotonic() - start < 30:
                report = json.loads(status.read_text())
                if report["scanned"] >= 512:
                    break
                time.sleep(0.1)
            return {
                "idle_median_rss_KiB": statistics.median(row[0] for row in readings),
                "idle_cpu_seconds": round(readings[-1][1] - readings[0][1], 2),
                "elapsed_seconds": round(time.monotonic() - start, 2),
                "files": 512,
                **{
                    key: report[key]
                    for key in ["scanned", "dropped", "errors", "skipped"]
                },
            }
        finally:
            process.terminate()
            process.wait(timeout=8)


if __name__ == "__main__":
    print(json.dumps(benchmark(), indent=2))
