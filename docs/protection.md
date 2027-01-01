# Protection and quarantine

Open **Protection**, choose a folder and scan. Treat findings as leads for review. Files can change after inspection, a rule can match a safe file, and unrecognized or skipped files may still be unsafe. Avoid opening a suspicious file.

## What gets checked

The default scanner compiles the system-owned XProtect YARA definitions installed on this Mac. It checks accessible, nonempty regular files up to 256 MiB, including hidden files. Folder scans stay on the selected volume and skip symlinks and offline placeholders. The desktop app, CLI, Downloads watcher and background monitor use the same inspection code with different scopes. Missing or incompatible rules cause an error. McClean ships no Apple signatures. These scans cover the local YARA rules only. Apple’s other security checks run independently.

The [CLI](cli.md) can check an individual file or a directory. The first command below checks only the selected file. The second checks Downloads and returns structured results.

```sh
mcclean malware "$HOME/Downloads/example.zip" --text
mcclean malware "$HOME/Downloads" --json
```

### Archive inspection

The default engine first checks the outer file. On macOS it also recognizes common archives by their headers, even if renamed. It falls back to the outer filename extension for older TARs and to flag some unsupported or damaged inputs. It reads eligible members in memory without opening applications, running scripts or writing extracted files. An **Archive ·** finding applies to the containing file. Moving it affects the entire archive.

| Scope | Default engine |
| --- | --- |
| Formats | Stored and DEFLATE ZIP entries, plain TAR and single-stream gzip, including eligible TAR.GZ files |
| ZIP-based documents and packages | Includes JAR, EPUB and Office Open XML files such as DOCX, XLSM and PPTM. Member bytes are checked without interpreting macros. |
| Nesting | Outer archive plus one nested level. The gzip wrapper in TAR.GZ consumes one level. |
| Outer archive | Up to 8 MiB for member inspection |
| Entries | 128 total, including directories and nested entries |
| Individual member | 4 MiB, including a decompressed TAR inside gzip |
| Expanded bytes | 16 MiB across the entire tree, also capped at 40 times the compressed input at each level |
| Time budget | 3 seconds across the tree, checked between operations, with a one-second YARA timeout per member |

The time budget is cooperative. Decoding and matching operations can finish after the deadline. Unsupported formats such as 7z, RAR, DMG and XAR packages receive only the outer scan. Encrypted, malformed, sparse or linked entries can stop inspection early. A known partial scan counts toward **skipped** even when the outer file was checked. Earlier matches are retained for unchanged inputs. Unknown or disguised formats may go unrecognized. A zero skip count cannot establish that every possible payload was inspected.

### Reading coverage

The default engine’s JSON `protection` object counts `archives` as recognized outer candidates, including unsupported ones, and `members` as nonempty inner items checked, including intermediate containers. One outer archive may contribute to both `visited` and `skipped`. The report counts one reason per incomplete outer input. Generic directory enumeration errors can also increase `skipped`.

| Reason | Meaning |
| --- | --- |
| `unsupported` | Recognized but unsupported format, codec, entry type or trailing stream |
| `encrypted` | An archive entry indicated encryption |
| `limited` | Archive size, entry, depth, expansion or time budget reached |
| `malformed` | Invalid, truncated or inconsistent archive data |
| `inaccessible` | Unreadable, linked, offline or out-of-scope path |
| `oversized` | Outer file exceeded the 256 MiB scan limit |
| `changed` | File identity or metadata changed during inspection |
| `failed` | Scanner or archive reader error, including a rule timeout |

### Optional ClamAV check

For a separate local opinion, request ClamAV explicitly from the CLI. It requires an existing, trusted `clamscan` installation under `/opt/homebrew` or `/usr/local` and a local official signature database. McClean does not install ClamAV, fetch definitions or launch it during normal scans. Maintain the database separately.

```sh
mcclean malware "$HOME/Downloads/example.zip" --engine clamav --json
```

This invocation uses ClamAV alone. Its JSON includes `findings`, `scanned`, `coverage` and `complete`. Check coverage even if `ok` is true. Alerts about encryption and scan limits indicate restricted inspection and do not establish malware. There is no automatic isolation from this command.

A request has a two-minute budget and considers up to 10,000 directory entries, 512 files, 64 MiB per file and 512 MiB in total. Path length, output size and the engine’s own expansion, recursion and time limits can further reduce coverage. Choose a smaller directory or individual files if a scan is partial. See the [ClamAV setup and report guide](second-engine.md) for details.

## Isolate or restore one file

1. Select one match on the Protection page. Choose **Quarantine → Isolate** and check the entire path before confirming. A file excluded from cleanup is ineligible.
2. Lightning McClean verifies the scan record and file identity again. The file must be a regular file owned by the current user in Downloads, Desktop or Documents on the same local volume as the private store. Links, hard-linked files, offline placeholders, hidden paths, iCloud ubiquitous items and app bundle contents are ineligible. Avoid any synchronized folder because a move can propagate to another device.
3. To undo a move, choose **Protection → Quarantine → Restore**. Only restore a trusted file. The app checks the held file’s SHA-256 digest, device, file and original parent directory identities. An occupied original name blocks restoration. The restored file retains owner-only read/write permissions with execute bits disabled. Restoring switches off automatic isolation.

The app stores the file under a generated name and a separate recovery record in `~/Library/Application Support/McClean/Quarantine`. The record includes its original path, rule, date, digest and file identities. Folder access is owner-only. A [no-overwrite rename](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/man/man2/rename.2) moves the file on the same volume. Quarantine holds up to 256 files and never automatically purges them. Removing the support folder destroys recovery data. Isolating a file does not free storage or stop a process already using it. The store is not a sandbox. Other processes with the same user privileges may access or modify it.

## Optional automation

**Watch Downloads** watches for directory changes while the desktop process is running. **Auto-isolate new downloads this session** requires separate confirmation every session. It only considers matches created after consent directly in Downloads. Nested items and matches beyond the first four candidates per event batch remain for review. Before the final move the app checks for cancellation and re-reads cleanup exclusions. A failed move leaves the match pending. Disable the option, stop watching or quit to end automatic isolation.

The independent **Background file monitor** observes eligible changes while signed in. Choose **Focused** for higher-risk file types and locations, or **All File Types** to also check ordinary and extensionless files. Both modes use local XProtect rules, inspect changes after writes and require manual review. Neither performs a scan of existing files on startup. It does not move files. Switching to that monitor turns off the Downloads watcher. See [background monitor scope](guide.md#optional-background-file-monitor).

Neither watcher blocks execution. They can miss events, short-lived files, protected locations or content that runs before inspection. The optional [Endpoint Security developer lab](endpoint.md) has its own experimental foreground host. It requires Apple approval and is excluded from release builds. Keep macOS protections enabled.
