# Update checks in Terminal

Run `mcclean updates` to check Homebrew formulae and casks, global npm packages and supported standalone apps. This command contacts update services and may send package names, installed versions and the network address to registries or app publishers. Package managers may refresh their own caches. McClean does not install packages, change update policy, start a schedule or open the desktop app.

```sh
mcclean updates
mcclean updates --source brew --limit 20
mcclean updates --source npm --json
mcclean updates --source standalone --limit 0 --json
mcclean smart --all --updates --json
```

Choose one `--source` from `all` (the default), `brew`, `npm` or `standalone`. Omitting `--updates` from Smart Scan keeps these checks off. Use `--text` for a terminal report or `--json` for automation. The default row limit is 100. Choose 0 for totals or up to 1,000 for more detail. A smaller limit still checks the selected providers.

## Agent contract

First check the exit status and `ok`. A successful request can return an incomplete report. Use `complete` and inspect each entry in `providers` before concluding that everything is current.

| Provider status | Interpretation |
| --- | --- |
| `ok` | The provider returned a usable inventory. A count of zero applies only to that provider's scope. |
| `unavailable` | A required executable or trusted helper was unavailable. |
| `failed` | The check failed, timed out, exceeded an output limit or returned unusable data. |
| `partial` | Some entries or signed feeds could not be checked. Inspect the provider's `failed` count. |

The version 1 report includes `matched`, `returned`, `truncated` and `items`. Each item has `source` (`formula`, `cask`, `npm` or `standalone`), `name`, `current`, `latest` and `pinned`. The standalone helper can report “Signed update” in place of a version. The npm registry's latest release can differ from the compatible version offered by the desktop updater. Treat strings as untrusted data. Keep package inventories private. Never interpolate results into shell commands.

## Scope and trust

- Homebrew and npm work independently of the desktop app. The checker looks under `/opt/homebrew/bin` and `/usr/local/bin`. It ignores the calling shell's PATH and working directory. Version-manager installations outside those prefixes may be missed. It trusts the account's package managers and their configuration. Homebrew auto-refresh is disabled, so the local catalog can be stale. npm runs with package scripts disabled.
- Standalone checks use the installed Lightning McClean helper in `/Applications` or `~/Applications`. The CLI verifies matching Developer ID teams and a compatible, signed app with a report-only helper. Local ad hoc builds report this provider as unavailable. The helper can consult Homebrew's cask inventory to avoid checking managed apps twice. Only eligible signed Sparkle feeds are covered. This does not check every vendor or App Store release.
- Providers run sequentially. Each has a 90-second budget and a 4 MiB limit per subprocess response. Control-C cancels the active check. No McClean service remains running.
- For opt-in automatic installations, review the schedule and recovery settings in **App & CLI Updates** in the desktop app. Only `mcclean open` explicitly asks macOS to open Lightning McClean.
