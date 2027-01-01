# Lightning McClean in the terminal

Run `mcclean tui` in a project, or pass a starting folder.

```sh
mcclean tui "$HOME/Projects"
```

The dashboard stays idle until you choose a tool. Type a command and press Return. It uses the current terminal without a desktop window, network request, background job or saved history. Filenames appear in your terminal scrollback.

| Command | What happens |
| --- | --- |
| `1` | Measure storage in the current folder. Repeat to refresh. |
| `g 3` | Enter the folder marked with `/` on row 3 and show its contents. Substitute any visible folder number. |
| `n`, `p` | Page through the current storage measurement without repeating the scan. |
| `u` | Go up one folder, stopping at the starting location. Press `1` to measure it again. |
| `2` | Show the ten largest eligible files of at least 50 MB. |
| `3` | Search relative paths for a case-insensitive substring and show the ten largest matches. Press Return on an empty query to cancel. |
| `4` | Start [interactive project cleanup](terminal-cleanup.md) for the current folder. Review a fresh scan, choose specific generated folders and confirm before anything moves to Trash. Return to the dashboard by leaving the review. |
| `q` | Exit the dashboard. |

Storage keeps up to 512 child measurements and groups the remaining bytes under **Other**. Sizes are logical estimates. Check the skipped count before drawing conclusions. The dashboard rejects linked starting paths and parent components, stays on the starting volume and never uses storage measurements to approve cleanup.

Both input and output must be attached to a terminal. Scripts and agents can use [the CLI](cli.md) with explicit `--json` output instead.
