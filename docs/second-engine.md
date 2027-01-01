# Optional ClamAV scan

Run a local second opinion on one file or a small folder.

```sh
mcclean malware "$HOME/Downloads/example.zip" --engine clamav
mcclean malware "$HOME/Downloads/example.zip" --engine clamav --json
```

Only this explicit option launches [clamscan](https://docs.clamav.net/manual/Usage/Scanning.html). It runs once for the selected files and loads its own signature database. Allow for that startup time, memory and temporary storage. McClean starts no daemon, installs nothing and never requests removal, quarantine or a signature download. Run the ordinary `mcclean malware PATH` separately to compare results with the built-in rules.

## Prerequisites

Install ClamAV separately and keep the [official signature database](https://docs.clamav.net/manual/Usage/SignatureManagement.html) up to date. McClean checks for `/opt/homebrew/bin/clamscan` and `/usr/local/bin/clamscan`, including links into the matching prefix's ClamAV Cellar. It checks ownership and permissions, clears the child environment, ignores the caller's `PATH` and passes fixed [scanner options](https://github.com/Cisco-Talos/clamav/blob/main/docs/man/clamscan.1.in). You must trust that installation and its libraries. McClean does not verify signature freshness or accept alternate database paths. A missing or unusable engine produces an error without switching engines.

## Automation

Use `--json` and parse `schema_version: 1`, `command: "malware"` and `engine: "clamav"` on success. Exit 0 and `ok: true` mean the command produced a report, including when it contains alerts. Invalid arguments return exit 2 and operational failures return exit 1 with the standard error object.

* Review `findings` for the absolute `path` and `signature` of each alert. Protect scan logs as private data. The child process arguments also include the selected paths.
* `matched` counts alert records, including encrypted content and limit alerts. Investigate these before drawing conclusions about a file.
* `visited` counts entries inspected, `scanned` counts files with recognized verdicts and `skipped` counts known omissions. A skipped directory counts once. Truncation can leave additional entries unvisited.
* `complete` requires at least one recognized result and no known omissions, warnings, errors or restricted verdicts. Check `coverage.truncated`, `coverage.changed`, `coverage.restricted`, `coverage.engine_warnings` and `coverage.engine_errors` when false. Even a complete scan with zero alerts cannot establish that a file is safe. ClamAV can miss threats or skip content inside containers.

## Scope and limits

McClean selects nonempty regular files on the selected device. It skips symlinks, offline placeholders flagged by macOS, inaccessible entries and names that cannot be safely represented in the engine's line-based output. It checks file identities before and after scanning. ClamAV opens paths itself, so use a stable local folder without concurrent writers. Changes during a scan can affect what the engine reads.

A request visits at most 10,000 entries through 32 directory levels, selecting up to 512 files, 64 MiB per file, 512 MiB total and 96 KiB of path arguments. The engine receives limits of 128 MiB of scan data per input, eight recursion levels, 256 contained files and a 15-second scan time per input. McClean stops the engine after a two-minute overall deadline or more than 256 KiB of output on either stream. These limits do not cap ClamAV's own memory use. Split a large folder into smaller batches when coverage is partial.
