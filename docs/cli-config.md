# CLI settings and cleanup exclusions

Run `mcclean config` or `mcclean config list --json` to inspect the current settings. Listing does not create files, start the desktop app or install a background service.

## Protect a project

```sh
mcclean config exclude "$HOME/Projects/Important"
mcclean config exclude "$HOME/Projects/Important/workspace"
mcclean config include "$HOME/Projects/Important"
mcclean config list --json
```

The last change removes the parent rule. The nested workspace rule remains. A protected file or directory stays visible in scans. CLI cleanup locks the item, its descendants and any folder that would remove it. Rules compare entire path components, ignoring case and matching equivalent Unicode spellings. Use the physical location without symlinks or `..` components. A rule may name a future path. Update rules after moving or renaming files.

- **CLI exclusions** are editable with `exclude` and `include`. They apply to terminal cleanup. To protect the same path in the desktop app, add it there as well.
- **Desktop exclusions** are additional protections for CLI cleanup. On macOS, McClean checks the `cleanupExcludedPaths` key in Lightning McClean preferences. Edit these rules in the desktop app. The CLI never changes them.
- **Scope** is local cleanup only. Excluding a folder does not hide its name or contents from reports. These rules do not restrict other applications, coding agents or cloud services.

With `--json`, the response includes `settings`, `exclusions`, `desktop_exclusions`, the requested `action` and whether a CLI setting `changed`. Both exclusion lists can reveal private paths.

## Set defaults

| Key | Default | Accepted values |
| --- | ---: | --- |
| `limit` | 100 | 1–10,000 rows in supported paged reports |
| `watch-interval` | 60 | 1–86,400 seconds |
| `growth-bytes` | 100,000,000 | 1–9,223,372,036,854,775,807 bytes |

```sh
mcclean config set limit 25
mcclean config set watch-interval 120
mcclean config set growth-bytes 500000000
mcclean config reset limit
```

Explicit command flags take priority. Resetting one key leaves all other settings and exclusions intact. A running watcher keeps the settings loaded when it started.

## Storage and recovery

The CLI writes `~/.config/mcclean/config.json` with owner-only permissions. Updates lock the directory and atomically replace the file. A missing file uses the defaults. Each preference file is limited to 1 MiB and each list to 4,096 rules.

When the CLI cannot safely read exclusions, cleanup stops. Check the owner and permissions, remove unintended links and repair malformed settings from a known good backup. Confirm the expected protections with `mcclean config list` before previewing cleanup again.
