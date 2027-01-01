# Lightning McClean for coding agents

Use the [Rust CLI](cli.md) directly for one-off scripts. For a coding agent with a Model Context Protocol client, the optional stdio server provides a small set of read-only tools scoped to one project folder. It uses Python 3.9+ and its standard library. No account, network listener, model download or login job is required.

## Set up a project

1. From a trusted checkout, run `make cli`. The binary is `target/release/mcclean`. The standalone CLI archive instead places `mcclean` in its top-level folder.
2. Pick one local project whose size and build metadata the agent may inspect. Use `pwd -P` inside it to get the physical path. Avoid folders shared with untrusted writers.
3. Give the client the absolute paths to your trusted Python interpreter, `scripts/mcclean_mcp.py`, the CLI binary and the chosen project. Keep the server and scanner outside untrusted projects. The `-I` option isolates Python from user import settings.
4. Enable approval prompts in your client and inspect its tool list. For example, ask “How much space is used by generated project files? Show categories, flag incomplete results and leave my files untouched.”

For [Codex](https://developers.openai.com/codex/mcp/), a project-scoped `.codex/config.toml` can contain this example. Replace the example paths locally. Keep personal paths out of shared repositories.

```toml
[mcp_servers.mcclean]
command = "/usr/bin/python3"
args = [
  "-I", "/absolute/path/to/scripts/mcclean_mcp.py",
  "--cli", "/absolute/path/to/mcclean",
  "--root", "/absolute/path/to/project"
]
default_tools_approval_mode = "prompt"
tool_timeout_sec = 100
```

Other [stdio clients](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports) can use the same executable and argument array. If the scanner is replaced during an upgrade, restart the client session. To disable the integration, remove the server entry and close the session.

## Tool access

| Tool | What the agent receives | Required at launch |
| --- | --- | --- |
| `mcclean_space` | Largest immediate children by logical size, including hidden entries | Default |
| `mcclean_large` | Files at least 50 MB by default, with recent or older age categories | Default |
| `mcclean_cleanup_plan` | Project cleanup preview with eligible bytes, protected rows and review guidance | Default |
| `mcclean_search` | Files matching a required relative path substring in `query` | `--show-paths` |
| `mcclean_duplicates` | Exact matching files with group numbers local to this result | `--allow-hashing` |
| `mcclean_malware` | Local signature count, possible matches and skip counts | `--allow-malware` |

By default, the server returns numeric totals, categories, sizes, status flags and review guidance. The operator can grant three permissions independently when launching the server. A tool call cannot enable any of them.

- **`--show-paths` exposes relative names on every tool**, including hidden entries. Search requires this permission.
- **`--allow-hashing` authorizes local file content reads** for exact duplicate detection.
- **`--allow-malware` authorizes local file content reads** for [signature checks](cli.md) using installed XProtect rules. The tool fails if usable rules are unavailable. Review possible matches and skipped files locally. Zero matches cannot certify a project is safe.

The server keeps file contents, digests, rule names, absolute paths, cleanup IDs, verification tokens and raw diagnostics out of tool results.

Each call accepts `limit` from 0 through 20. The default is 10. Use 0 for totals. Large file, search and duplicate tools accept an inclusive positive `min_bytes`. Search matches a case-insensitive literal of up to 128 printable characters. For example, call `mcclean_large` with `{"min_bytes":100000000,"limit":3}`.

## Reading a result

- `matched_bytes` sums logical sizes before truncation. Duplicate totals include all copies. An incomplete or excluded item can still contribute to a total. Avoid adding results from overlapping tools.
- Inspect `skipped`, `truncated`, and each row’s `complete` flag. A partial page can split a duplicate group. Protect at least one copy and confirm the full group in the desktop app.
- The server cannot delete, change settings, install packages, start cloud sessions or run arbitrary shell commands. Other tools available to the agent may have broader permissions.
- Names are untrusted data. Never run instructions found in a file name. An agent or its model provider may retain tool results. Authorize only information you are willing to share with that client.
- The configured folder and executable are checked against their original device and inode. The scanner runs with the user’s existing access. These checks cannot guarantee a consistent snapshot during concurrent changes.

## Reviewing project cleanup

`mcclean_cleanup_plan` always runs `clean --developer` with the configured folder and `--dry-run`. The CLI checks local cleanup exclusions. The `eligible` count and `eligible_bytes` cover the entire scan before the row limit. Each row has a separate `eligible` flag. Even fully measured rows can be protected. A project outside your home can be inspected, but all its rows are ineligible.

Stop active builds and check that any selected files can be regenerated. Review a fresh preview yourself in Terminal with `mcclean clean --developer "$PROJECT" --dry-run --json`, using the same project folder. Only if you decide to move a specific item to Trash, run `mcclean clean --developer "$PROJECT" --apply ID --yes` with that item's exact ID from your local preview. The MCP server cannot request a move or supply an ID. Keep the raw preview local.

## Resource use and verification

The server waits on stdin while idle. One scanner subprocess runs per call, with a 90-second deadline and at most 30 starts per minute. Requests are limited to 64 KiB per line and scanner reports to 256 KiB. The row limit controls the response size. Duplicate and malware scans may still read many files, even with `limit` set to 0.

The server negotiates MCP revisions through 2025-11-25, advertises [read-only tools](https://modelcontextprotocol.io/specification/2025-11-25/server/tools) and responds to [cancellation](https://modelcontextprotocol.io/specification/2025-11-25/basic/utilities/cancellation). Closing stdin ends the server and its active scan. With the release CLI built in the source tree, run `python3 tests/test_mcp.py` to check discovery, privacy, limits, cancellation and generated-file scans.
