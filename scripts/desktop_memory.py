"""Sample macOS processes by PID while both desktop apps display the same results."""

import argparse
import json
import statistics
import subprocess
import time

from background_benchmark import footprint


def measure(pids):
    samples = {pid: [] for pid in pids}
    started = time.monotonic()
    for i in range(21):
        if i:
            time.sleep(max(0, started + i - time.monotonic()))
        rows = subprocess.check_output(
            ["/bin/ps", "-p", ",".join(map(str, pids)), "-o", "pid=,rss=,time="],
            text=True,
        )
        for row in rows.splitlines():
            pid, rss, cpu = row.split()
            minutes, seconds = cpu.split(":")
            samples[int(pid)].append(
                (int(rss), footprint(int(pid)), int(minutes) * 60 + float(seconds))
            )
    output = {}
    for pid, values in samples.items():
        if len(values) != 21:
            raise RuntimeError(f"PID {pid} did not survive the sample period")
        rss, physical, cpu = zip(*values)
        output[pid] = {
            "median_rss_KiB": statistics.median(rss),
            "median_footprint_KiB": None
            if None in physical
            else statistics.median(physical),
            "cpu_seconds": round(cpu[-1] - cpu[0], 2),
        }
    return output


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pids", nargs="+", type=int)
    print(json.dumps(measure(parser.parse_args().pids), indent=2))
