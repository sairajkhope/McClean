# Lightning McClean in Terminal

`mcclean` is a standalone Rust CLI. Scans run headlessly and require no background service. Local changes require explicit commands. `clean` can move reviewed items to Trash, `tui` can start interactive cleanup and `config` can change CLI settings. Update checks do not install anything.

## Build and install

Install the standalone CLI with `brew install sairajkhope/tap/mcclean`. Update with `brew update` and `brew upgrade sairajkhope/tap/mcclean`. See the [Homebrew guide](homebrew.md) for tools, desktop installation and MCP paths.

### Manual build

From a source checkout with the [build prerequisites](../README.md), run the following commands.

```sh
make cli
./target/release/mcclean --version
make install-cli
export PATH="$HOME/.local/bin:$PATH"
mcclean --help
```

The default destination is `~/.local/bin`. If necessary, add the `export` line to `~/.zshrc` for future shells. You can also use `make install-cli BINDIR=/absolute/path` to choose a writable directory already on your `PATH`. The installer only replaces its own unchanged copy. Running the same command again updates it. To uninstall, remove the installed `mcclean` file and its `.mcclean.sha256` receipt from that directory. The desktop app uses its own copy.

`make package-cli` builds a standalone local archive. After extraction, run `./mcclean schema --json` in the extracted directory. The included Python example works with `python3 examples/agent_scan.py . --cli ./mcclean`.

For Bash, Zsh or Fish, generate a completion script with `mcclean completions bash`, `mcclean completions zsh` or `mcclean completions fish`. For example, load Bash completions for one session with `source <(mcclean completions bash)`. For Zsh save the output to a file named `_mcclean` on your `fpath` before running `compinit`. The archive includes all three scripts. For maintainers, see [Homebrew packaging](homebrew.md) and [signed binary distribution](distribution.md).

## Opening the desktop app

Run `mcclean open` by itself to open or focus Lightning McClean. macOS selects the registered app by name. No scan, results, arguments or paths are forwarded. The shortcut is excluded from `schema --json` and the MCP tool list. A successful launch request returns 0 with no output. If macOS cannot find or open the app, the command returns 1. Install Lightning McClean and open it once from Finder, or run `make run` from a trusted checkout.

No scan command or error opens McClean. macOS can still ask for [permission to access protected folders](https://support.apple.com/guide/security/controlling-app-access-to-files-secddd1d86a6/web). For unattended work, test the intended folder under the same account and terminal or agent first. The separately enabled background file monitor can open McClean when it detects a possible match.

## Choose a workflow

| Command | Scope and safeguards |
| --- | --- |
| `mcclean doctor` | Check local capabilities, optional executables and the current account. Presence checks cannot confirm signing, access or scan coverage. Inspect `ready` and each check. |
| [`mcclean smart --all`](cli-smart.md) | Summarize cleanup, Downloads duplicates, local protection and sleep blockers sequentially. Add `--updates` for network checks. `--folder` changes only duplicates and protection. Paths require `--paths`. |
| [`mcclean clean --dry-run`](terminal-cleanup.md) | Review eligibility. Use `--developer .` for project artifacts or omit it for caches, logs and Xcode data. `--interactive` requires a terminal. Scripted moves require exact reviewed `--apply ID` selections and `--yes`. |
| [`mcclean tui .`](cli-tui.md) | Browse, search and review cleanup using a terminal. No mouse or GUI required. |
| [`mcclean diff .` and `mcclean watch .`](cli-history.md) | Compare against desktop history or two saved snapshots. Watch a folder in the foreground. Use `--once` or `--count N` for a finite stream. |
| [`mcclean updates`](cli-updates.md) | Check online sources. Use `--source brew`, `npm` or `standalone` for a single provider. Standalone checks require a compatible Developer ID–signed helper. |
| [`mcclean config list`](cli-config.md) | Inspect CLI defaults and cleanup exclusions. Terminal cleanup also respects desktop exclusions. CLI rules apply only to the CLI. |
| [`mcclean malware PATH`](protection.md) | Scan one file or folder. An optional [`--engine clamav`](second-engine.md) runs a separate local engine if installed. |

## Common workflows

```sh
# Inspect a folder, then narrow the search
mcclean space "$HOME/Downloads" --limit 10
mcclean search . --query .zip --min-bytes 1000000 --limit 20
mcclean large "$HOME/Downloads" --min-bytes 50000000 --json

# Review recognized build folders or just get totals
mcclean developer "$HOME/Projects" --kind 'Rust builds'
mcclean developer "$HOME/Projects" --limit 0 --json

# Compare local files by content or summarize storage
mcclean duplicates "$HOME/Documents" --limit 20 --json
mcclean snapshot "$HOME/Documents" --json

# Inventory files in a synced folder, without a cloud API login
mcclean cloud "$HOME/Library/Mobile Documents/com~apple~CloudDocs" --json

# Inspect downloads using the local rules available on this Mac
mcclean malware "$HOME/Downloads" --json
```

Run `mcclean schema --json` to discover all commands, arguments, compatible flags and output fields. It includes `smart`, `cleanup`, `models`, `apps`, `startup`, `related BUNDLE_ID`, `cloud-duplicates` and `verify`.

Bare `smart` reports cleanup candidates. Neither `space` nor `smart` keeps an index between CLI calls. For a project-scoped read-only interface, see [MCP setup](mcp.md).

**Pass `--json` explicitly in scripts.** From 0.7.0, piped public scans use the paginated version 1 envelope even without flags. Earlier versions returned an unbounded report for bare pipes. Only the private desktop helper retains that protocol. Use `--text` to redirect the terminal layout. Both relative and absolute folder paths work in all output modes. The scanner rejects `..` components and linked or inaccessible roots. Quote paths with spaces, use `./-name` for a leading dash and choose a folder you have permission to inspect.

### Filtering and scope

- `--query TEXT` matches a case-insensitive literal substring. `search` requires a query. `search` and `large` check paths relative to the chosen folder. Other item scans filter the absolute paths in their results. `--kind TEXT` matches an entire category, ignoring case.
- `search`, `large` and `duplicates` walk personal folders on the same volume. They skip hidden entries, the home Library, common app and document packages, symlinks, online-only placeholders and files with multiple hard links. `search` looks at names and paths, never file contents. `space` and `snapshot` use a different scope and can include hidden children.
- `--min-bytes N` is inclusive. The default is 0 for `search`, 50,000,000 for `large` and 1 for `duplicates`, `cloud` and `cloud-duplicates`. Only `search` accepts 0. The cloud commands require a local iCloud Drive or File Provider folder. Cloud duplicate scans use downloaded files only.
- `malware --since N` selects files with a modification or metadata change time at or after Unix second `N`. The scanner checks nonempty local files up to 256 MiB with available XProtect YARA rules. On macOS, [bounded archive inspection](protection.md) recognizes small ZIP, TAR and single-stream gzip archives by content, including one nested level. Inspect `protection` for coverage counters. Partial inspections can increase the skip count. A member finding identifies its containing archive. Missing or unusable rules cause an error. A successful scan can contain findings or skipped files.
- `--limit N` defaults to 100 rows in general scan reports. The CLI setting `limit` can change this. Smart Scan, cleanup, updates and history have command-specific limits. `--limit 0` requests totals. `--offset N` skips rows. The sum cannot exceed 10,000. Narrow the scope or query for larger result sets. Each invocation scans again, so pages can shift if files change. The `snapshot` format has its own fixed cap and accepts only output flags.

With `search` or a bounded `large` scan, the scanner streams directory entries and keeps the best `offset + limit` candidates plus pending directories. Only returned candidates need fingerprints. Other commands may need the whole result set internally, especially to establish duplicate groups. A row limit bounds the output. Each scan still visits the selected scope.

## For agents and scripts

The [Python example](../examples/agent_scan.py) passes an argument array, enforces a timeout, checks the response and leaves paths out of its summary.

```sh
mcclean schema --json
python3 examples/agent_scan.py "$HOME/Projects" --cli ./target/release/mcclean
```

Read one JSON object from stdout for a single report. For `watch`, parse one object per line. Request `--once` for one sample. Check the schema’s per-command `read_only` field before granting direct CLI access. Never forward an agent-provided argument list to an unrestricted shell. Keep stderr separate for diagnostics. Check the process status and `schema_version` before using any rows. Version 1 uses the following conventions.

| Exit | Meaning | Response |
| --- | --- | --- |
| `0` | Success, including empty results or malware findings | `ok` is true and `command` identifies the result |
| `1` | Operation failed, such as an inaccessible folder | `ok` is false and `error.code` is `runtime` |
| `2` | Invalid invocation | `ok` is false and `error.code` is `usage` |

Errors include a human-readable `error.message`. For example, `mcclean search . --json` returns the following error because the query is missing.

```json
{"schema_version":1,"ok":false,"error":{"code":"usage","message":"search requires --query TEXT"}}
```

Item reports include the following fields.

| Field | How to use it |
| --- | --- |
| `matched`, `matched_bytes` | Count and sum after filtering, before pagination. Logical sizes can differ from disk usage and reclaimable space. Duplicate totals include every copy. |
| `returned`, `offset`, `truncated` | `truncated` is true when the response omits any matches, including earlier pages. More rows remain when `offset + returned < matched`. |
| `visited`, `skipped`, `millis`, `signatures` | Scanner counters, elapsed milliseconds and number of rules loaded. Scope exclusions may happen without increasing `skipped`. |
| `reused` | Count of reused folder measurements. This is zero for standalone CLI commands. Eligible storage rows can include `reusable: true`, listed under `optional_item` in the schema. This describes a folder measurement and never authorizes cleanup. |
| `items` | Sorted by descending bytes, then duplicate group and path. Each item includes `path`, `kind`, `bytes`, `modified` in Unix seconds, `directory`, `complete`, `token`, `identity` and nullable `group`. |

`snapshot` returns `entries`, a name-to-byte-count map for up to 512 children, plus `other` bytes, `omitted` count, `visited` and `skipped`. It writes no history file.

`verify` consumes the `items` array from a previous report on standard input. Input is limited to 10,000 items and 16 MiB. Inspect `verification.requested`, `verified`, `rejected` and `complete` before using a result. Exit 0 can include rejected rows. With `jq` installed you can recheck a page directly.

```sh
mcclean developer "$HOME/Projects" --json --limit 20 | jq '.items' | mcclean verify --json
```

Treat paths as untrusted data. Never interpolate them into shell commands. Keep reports local unless the user has approved sharing their contents. Use only items from a trusted local scan for verification. `verify` rechecks fingerprints and applicable markers or duplicate hashes. It cannot authorize deletion. A filtered page can split duplicate groups, and files can change after any check. Review incomplete rows and skipped counts before drawing conclusions.
