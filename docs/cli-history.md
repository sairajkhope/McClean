# Storage history from Terminal

Use `diff` to find where space went and `watch` to follow a folder while a build or download runs. Both commands read metadata and run in the foreground. They leave files, desktop history and background services unchanged.

## Compare two points in time

Save the baseline and any redirected output **outside the measured folder**. The files can contain private names. Give both snapshots the same scope because the snapshot format does not include a root path.

```sh
umask 077
mcclean snapshot ./project --json > before.json
# Run the build or other work here.
mcclean diff before.json ./project --text
mcclean snapshot ./project --json > after.json
mcclean diff before.json after.json --limit 20 --json
```

Use `mcclean diff "$HOME/Projects"` for a folder previously measured in the desktop app. McClean compares the latest Storage Time Machine entry for that exact folder with a fresh measurement. If no matching record exists, save a baseline as above.

Use physical paths without symlinks or `..` components. Explicit snapshot files must be regular files up to 1 MiB and contain a successful version 1 snapshot or the original snapshot object. Desktop history comes from `~/Library/Application Support/McClean/storage.json`. It must be a private, single-link file owned by the current user, with at most 30 records and a size of at most 16 MiB.

## Watch a folder

```sh
mcclean watch ./project --interval 30 --threshold 50000000
```

A continuous watch on macOS listens for filesystem events before the initial walk. It coalesces bursts, remeasures after activity and waits at least the chosen interval between walks. Quiet folders need no periodic scans. Stop with Control-C. Events can be delayed or missed, especially on remote volumes. Use timed samples for a fixed observation window or where filesystem events are unavailable.

```sh
mcclean watch ./project --once --json
mcclean watch ./project --count 3 --interval 5 --threshold 1024 --json
```

- `--once` returns a baseline immediately. `--count N` returns 1–10,000 samples including the baseline. These modes skip event registration. Each later sample walks the folder even when idle. Allow time for the walks as well as the intervals.
- `--interval` accepts 1–86,400 seconds and defaults to 60. `--threshold` accepts 1–9,223,372,036,854,775,807 bytes and defaults to 100,000,000.
- Both commands accept `--limit 0` for totals only, or 1–10,000 rows. The default is 100. The [CLI settings](cli-config.md) keys are `limit`, `watch-interval` and `growth-bytes`. Flags override settings at startup.

## Interpret output

Use `--json` for automation. McClean flushes one JSON object per result, including each watch event. Successful results include `schema_version: 1`, `ok: true` and the command name. Use `--text` to display escaped names when piping human-readable output.

| Event | Meaning |
| --- | --- |
| `diff` | A comparison of the supplied measurements. |
| `baseline` | First watch measurement. Previous bytes and delta are null. |
| `growth` or `shrink` | The absolute net change reached the threshold. This measurement becomes the new baseline. |
| `coverage` | The skipped count changed. Check permissions and availability. This resets the baseline even if the threshold was reached. |
| `sample` | A timed measurement below threshold. The baseline stays in place so smaller changes accumulate. |

`before_bytes`, `after_bytes` and signed `delta_bytes` use logical file sizes. Changes in these totals can differ from free disk space. A snapshot retains the largest 512 top-level names and includes the rest in its total. Links are not followed. `visited` counts the latest walk. A nonzero `skipped` means the comparison is partial. Check `skipped_before` and `skipped_after` separately.

`items` lists changed top-level names by absolute byte change, then name. Each row includes `name`, both byte counts and the signed delta. A missing side is null. If that side omitted or skipped entries, McClean withholds the ambiguous row and increments `uncertain`. Check `omitted_before` and `omitted_after` for each snapshot. `matched`, `returned` and `truncated` describe the row limit. The sum of displayed rows can differ from the total change.
