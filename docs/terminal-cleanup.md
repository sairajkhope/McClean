# Terminal cleanup

`mcclean clean` previews local cleanup candidates. It requires no account or background service and never opens the desktop app. Only an explicit confirmation can move a selection to the current user's Trash. Stop builds and close affected apps first. Review each path and make sure you can regenerate the contents or restore them from a backup.

## Review the scope

```sh
mcclean clean
mcclean clean --developer "$HOME/Projects" --dry-run
```

The default scope checks visible entries in `~/Library/Caches`, `~/Library/Logs`, `~/Library/Developer/Xcode/DerivedData` and `~/Library/Developer/Xcode/iOS DeviceSupport`. It leaves Downloads out. Keep logs and device symbols you need for debugging.

`--developer FOLDER` switches to generated project artifacts under that folder. The scanner looks for evidence of Rust, Swift, Node, Next.js and Python builds or dependencies. For example, a Rust `target` folder needs a sibling `Cargo.toml` and a `.rustc_info.json` inside it. Moving it to Trash makes the next build regenerate the outputs. Files you placed there manually move too.

## Choose items in Terminal

```sh
mcclean clean --interactive
mcclean clean --developer "$HOME/Projects" --interactive
```

Use `next` and `prev` to page through the list. Enter row numbers such as `1,3`, review the selected paths and type `TRASH` to confirm. Enter cancels at the confirmation prompt. A successful batch leaves the remaining rows available without rescanning the entire folder. Check the new row numbers before selecting again. Press Enter at the selection prompt to finish.

This mode requires a terminal on both input and output. Scripts should use JSON previews.

## Use a reviewed selection in a script

```sh
mcclean clean --developer "$HOME/Projects" --dry-run --json
```

Inspect the paths, sizes and kinds. Obtain approval for the specific items before moving them. Set `REVIEWED_ID` to the exact eligible item's ID from that preview. Keep the same scope and project folder.

```sh
mcclean clean --developer "$HOME/Projects" --apply "$REVIEWED_ID" --yes --json
```

Repeat `--apply ID` for up to 100 distinct reviewed items. For default cleanup omit `--developer FOLDER` in both commands. An ID is a 64-character lowercase hexadecimal fingerprint bound to the scope, path, kind, filesystem identity and measured tree metadata. It does not prove that every byte of content is unchanged. Paths, row numbers, wildcards and blanket approval cannot substitute for IDs.

- JSON responses use `schema_version` 1 and `ok`. A successful preview reports `command` `clean`, `mode` `dry-run`, `scope`, `root`, `matched`, `matched_bytes`, `eligible`, `eligible_bytes`, `visited`, `skipped`, `millis` and `items`. Keep reports private because they include absolute paths.
- Each item includes `path`, `kind`, `directory`, `bytes`, `modified`, `complete`, `eligible`, `reason` and `id`. A complete measurement can still be locked. Locked rows have a null ID.
- Preview pagination accepts `--offset N` and `--limit N` with defaults of 0 and 100. Use a limit of 0 for totals or up to 1000 for details. Counts refer to the full scan. `truncated` indicates an incomplete page of the full result set. Compare `offset + returned` with `matched` to tell whether more rows follow. Each invocation scans afresh.
- Successful application reports `mode` `apply`, `moved`, `moved_bytes` and selected `items` with their actual `trash_path`. Exit status 0 indicates success, 2 indicates invalid arguments and 1 indicates an operational error. Check `error.message` on failure. Never retry a move automatically.

## Limits and recovery

Moves require the real account home on macOS. Projects outside it can be inspected with locked rows. The CLI checks ownership, links, protected locations, incomplete measurements, known cloud locations, placeholders and desktop and CLI exclusions. Use `mcclean config exclude PATH` to protect additional locations, including custom sync folders the scanner may not recognize. See `mcclean config list` for current rules.

The CLI checks the whole selection first and rechecks individual entries before moving them. Unknown, excluded or stale IDs require a new preview. Files can still change during a scan. A batch is a sequence of moves. If a move fails the CLI stops, leaving earlier moves in Trash and the remaining items untouched.

**Read the receipt even on exit status 1.** If part of the selection moved, JSON includes `ok` set to `false`, `error.code` set to `runtime` and the reason in `error.message`. The `moved` and `moved_bytes` totals count completed moves only. The `items` array lists each completed move in selection order with its original `id`, `path` and actual `trash_path`. Text and interactive modes print the original and destination paths for each completed move. Check these paths before previewing again.

To restore an item, open Trash in Finder and move it back to its original parent folder. Use the reported destination in case the name changed to avoid a collision. Check for newly generated replacements first. The CLI never empties Trash. Moving items on the same volume does not immediately reclaim disk space.
