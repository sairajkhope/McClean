# Incremental Space Explorer

**Rescan** can reuse measurements of unchanged folders after a large scan. A full scan measures everything again. Choose the full option after changing permissions or when you need to check a rapidly changing project. Opening a different folder starts a separate measurement.

Space Explorer needs to know which folders changed and how many bytes they contain. A local filesystem event stream and the Rust scanner provide those answers. There is no embedding model, content index, external service, account or persistent database. This feature does not affect the standalone `mcclean space` command.

## What happens during a refresh

1. A scan of a local APFS directory starts a temporary FSEvents stream before walking the tree. The watcher remembers changed top-level names only. The filesystem root `/`, network mounts and unsupported locations use the full scanner.
2. A full walk with at least 16,384 visited entries can keep up to 1,024 complete top-level folder measurements, subject to a 512 KiB estimated row budget. The change set is separately capped at 1,024 names and 4,096 events per interval. Rows containing hard-linked files, inaccessible entries, skipped mounts or offline placeholders cannot be reused.
3. On rescan the app allows 20 milliseconds for recent kernel events to reach the service, then drains queued changes off the main thread. It withholds changed folders from reuse, including the enclosing top-level folder of a file edited several directories down.
4. The Rust helper enumerates the root anew. It checks each proposed folder’s current identity, modification timestamp, device and readability. It measures all other entries normally. Deleted folders disappear, new folders are measured, and individual top-level files are always read from disk.
5. A second drain checks for changes during the walk. A stream gap, dropped events, root change, mount change or excessive activity invalidates the index. A refresh that may already have reused stale measurements fails with a request for a full scan.

The session expires two minutes after the original measurement even if the user repeatedly refreshes. Leaving the tool, canceling a scan or clearing its results drops the active index. Small scans release the stream after the initial walk. There is no login job or periodic rescan.

The checked count describes entries visited this time. A reused folder counts as one visited entry. The scanner’s reported time excludes event delivery and UI work. Filesystem notifications can arrive late and a running program may write at any point. A report is a point-in-time estimate. The index never approves a selection, verifies a deletion or bypasses the ordinary fresh checks before a move.

## Testing

`make check` runs [the native index tests](../tests/SpaceIndexTests.swift). They compare refreshed output to a complete walk after a nested edit, creation, rename and removal. They also check hard links, explicit full scans, cancellation, navigation and independent rejection of a stale cleanup token. The test prints whether the Mac exercised live reuse or only the full-scan fallback.

For an optional timing comparison use the [generated project fixture](../scripts/benchmark.py) on local APFS. Choose a fresh folder name for each generation.

```sh
make native-test
python3 -c 'from scripts.benchmark import BASE, generate; generate(BASE / "build" / "IndexProjects")'
MCCLEAN_INDEX_BENCH_FOLDER="$PWD/build/IndexProjects" build/tests/native
```

The timing step reads the supplied folder without changing it. It alternates a forced full walk and an unchanged refresh for one warm-up and nine measured pairs. It checks equal ordered paths, sizes and fingerprints with zero skipped entries and requires observable reuse. Wall time includes stream setup, event delivery, process launch and result decoding. A small or actively changing folder is unsuitable for this comparison.
