"""Collect license files from the locked crates for this Mac, including build tools."""

import json
import subprocess
from pathlib import Path


def capture(*args):
    return subprocess.check_output(args, text=True)


target = next(
    line.split()[1]
    for line in capture("rustc", "-vV").splitlines()
    if line.startswith("host:")
)
packages = json.loads(
    capture(
        "cargo",
        "metadata",
        "--format-version",
        "1",
        "--locked",
        "--filter-platform",
        target,
    )
)["packages"]
licenses = {}
for package in packages:
    if not package["source"]:
        continue
    label = f"{package['name']} {package['version']} ({package['license']})"
    folder = Path(package["manifest_path"]).parent
    files = sorted(
        file
        for file in folder.iterdir()
        if file.is_file()
        and file.name.upper().startswith(("LICENSE", "NOTICE", "COPYING"))
    )
    if not files:
        raise RuntimeError(f"Review missing license for {label}")
    for file in files:
        licenses.setdefault(file.read_text(), []).append(label)
print("Rust dependency notices, including build and test dependencies")
for body, names in licenses.items():
    print("\n" + "-" * 72)
    print(*names, sep="\n")
    print("\n" + body)
