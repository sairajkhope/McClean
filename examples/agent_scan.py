"""Print a small read-only report. Pass one folder as a separate argument."""

import argparse
import json
import subprocess
from pathlib import Path


def scan(folder: Path, cli: str = "mcclean") -> dict:
    result = subprocess.run(
        [cli, "developer", str(folder.absolute()), "--json", "--limit", "20"],
        stdin=subprocess.DEVNULL,
        check=False,
        capture_output=True,
        timeout=120,
    )
    report = json.loads(result.stdout)
    if report.get("schema_version") != 1:
        raise RuntimeError("Unknown scanner response version")
    if result.returncode or not report.get("ok"):
        raise RuntimeError(report["error"]["message"])
    if report.get("command") != "developer":
        raise RuntimeError("Unexpected scanner response")
    # Treat file names as untrusted data. Keep full paths and verification
    # metadata local and off the agent's transcript.
    return {
        "matched": report["matched"],
        "logical_bytes": report["matched_bytes"],
        "skipped": report["skipped"],
        "truncated": report["truncated"],
        "sample": [
            {k: item[k] for k in ("kind", "bytes", "complete")}
            for item in report["items"]
        ],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--cli", default="mcclean")
    args = parser.parse_args()
    try:
        print(json.dumps(scan(args.folder, args.cli), indent=2))
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.TimeoutExpired) as exc:
        parser.exit(1, f"Scan failed: {exc}\n")
