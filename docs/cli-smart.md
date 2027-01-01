# Smart Scan in Terminal

Run `mcclean smart --all` for a read-only summary of cleanup candidates, duplicate groups, potential malware matches and sleep blockers. Each check finishes before the next one starts. The command opens no window, installs no updates and moves no files.

```sh
mcclean smart --all
mcclean smart --all --json
mcclean smart --all --folder ./Incoming --paths --limit 10 --text
mcclean smart --all --updates --json
```

## Scope

| Stage | What it checks |
| --- | --- |
| `cleanup` | User caches, logs, Xcode DerivedData and iOS DeviceSupport, plus installers and large files at the top level of Downloads. |
| `duplicates` | Exact duplicate groups in Downloads or the selected folder. Matches require full SHA-256 hashes. The summary counts all matching files in `matched` and distinct groups in `groups`. |
| `protection` | Available local XProtect rules against eligible files in Downloads or the selected folder. Inspect `signatures`, `skipped` and `coverage`. A result with no matches cannot establish that a file is safe. |
| `maintenance` | Distinct process names currently requesting that the Mac stay awake, using `pmset -g assertions`. Only the count is returned. |
| `updates` | Disabled by default. Explicit `--updates` checks for available software updates and reports the count. This may send package names and versions to package registries or app publishers. |

**Scope matters for agents.** `--folder FOLDER` changes only the duplicate and protection stages. Cleanup still checks the user's home locations and maintenance still checks system sleep assertions. Use the individual project-scoped commands when access must stay inside one folder.

The original `mcclean smart` command continues to return the cleanup inventory alone. Its output format differs from `smart --all`.

## Interpreting results

Piped output defaults to JSON. Use `--json` in scripts or `--text` to retain terminal formatting. In JSON mode a completed command returns exit status 0 and one object containing `schema_version: 1`, `ok: true`, `command: "smart"`, `all: true`, `complete`, `paths` and `stages`. Inspect every stage before acting. File findings do not cause a nonzero exit code.

- `ok` as a stage status means the check finished within the stated scope without reported skips.
- `partial` means the stage returned results with skips or incomplete coverage.
- `error` means that check could not run successfully. Other checks remain available.
- `disabled` means optional update checks were left off.

Top-level `complete` is false if an enabled stage reports `partial` or `error`. A finished check cannot establish that files are safe or that all rows are displayed. When update checks are disabled, update availability is unknown.

Summaries omit paths, hashes, app names and process names. Add `--paths` only if the recipient may see absolute local paths. This returns up to 20 rows per file stage by default. `--limit N` accepts 0 through 100. A stage's `truncated` flag means the displayed rows are a subset. Duplicate group numbers are local to this output, and a capped sample can split a group. Use a fresh dedicated scan before any cleanup decision.

Only the cleanup stage reports `logical_bytes`. A single installer may also be a duplicate or a protection finding. Adding stage sizes would double count those files. A logical size estimate cannot promise space reclaimed.

The duplicate stage retains up to 65,536 candidate files and 8 MiB of candidate path bytes for matching. Excess candidates count as skipped, set `candidate_limit_reached` and make the result partial. Use `mcclean duplicates FOLDER --json` for a larger comparison or narrow the folder. That command may consume more memory. File stages still traverse their scope even when path output is off. macOS can prompt for access to protected folders.
