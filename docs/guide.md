# Lightning McClean user guide

Version 0.7.0 · [Get started](../README.md) · [Terminal](cli.md) · [Coding agents](mcp.md) · [Feature coverage](parity.md)

## Identity

The lightning mark, porcelain-and-citron palette, and interface language are documented in the [brand guide](brand.md). Existing settings, accounts and history keep their original storage identifiers. Disable optional schedules before switching app locations, then enable them from the new bundle.

## Run

Build on macOS with a recent Xcode toolchain including Clang and libclang, Rust stable (edition 2024), Cargo, Python 3 and Make. The deployment target is macOS 14. The build uses the current CPU architecture and a local ad hoc signature. The first build fetches the pinned Sparkle and YARA releases from GitHub and checks both SHA-256 digests before extraction.

```sh
make run
```

Open `build/Lightning McClean.app` directly after building. You can drag it into Applications. This build has no Developer ID signature or notarization. Run `make check` for Rust integration tests, native integration tests, type checking, formatting checks and Clippy. The default tests simulate the final move. To exercise macOS Trash with a generated Rust target and a disposable file, run `build/tests/native --exercise-trash` after the checks. It attempts to restore both before teardown.

## What to try

Choose **Overview → Start Smart Scan**. Local checks run one at a time. You can use the app without a Lightning McClean account or cloud connection.

1. **Cleanup** checks the standard System Junk locations plus installers and files of at least 50 MB directly inside Downloads. **Duplicates** and **Protection** scan Downloads separately. **Maintenance** checks for processes keeping the Mac awake.
2. Use **Skip** during a file scan to continue to the next check. **Cancel** stops the run and keeps completed checks available. Check the skipped counts and any errors before drawing conclusions.
3. Choose **Review** beside a result. Use the magnifying glass to inspect a location in Finder. Nothing is preselected. **Review Selection** lists every checked path, including any hidden by filters. Confirm **Move to Trash** only after checking the full paths. **All results** clears your selection and returns to the summary. A file may appear in several checks, so avoid adding their totals.
4. For updates, choose **Check online** or enable **Include online update checks in Smart Scan** for this session. Checks contact package registries and app publishers. Smart Scan never installs updates.

### Choose a tool

| Tool | What to try |
| --- | --- |
| System Junk | Inspect visible entries in user Caches, Logs, Xcode DerivedData and iOS DeviceSupport. Use [Deep cleanup](deep-clean.md) for supported app caches, Mail downloads and Trash. |
| Large Files | Choose a folder or start with Downloads. Set a size threshold and filter by whether the last modification was over 180 days ago. |
| Duplicates | Find [exact copies or visually similar photos](#duplicates-and-photos). |
| Uninstaller | Review installed apps and related data, or check for [possible leftovers](deep-clean.md) from removed apps. |
| Space Explorer | [Compare folder sizes](#space-explorer), inspect a map and drill down to find large files. |
| Developer Cleanup | [Review build outputs](#developer-cleanup), environments, downloaded models and dangling Docker images. |
| Storage Time Machine | [Compare snapshots](#storage-time-machine) or create a [growth alert](automation.md) that leads to a fresh scan. |
| Cloud Cleanup | Inspect [Finder sync folders](#cloud-files) for large files, online-only items and local duplicates. |
| Cloud Accounts | [Connect a provider](cloud.md) to search unsynced folders or inspect duplicate candidates. |
| Protection | [Check local files](#protection), review suspicious downloads and manage quarantine. |
| App & CLI Updates | [Check or schedule updates](#updates), compare publisher releases and restore a previous signed app. |
| Startup Items | Inspect user and local launch agent and daemon plists. Open Login Items in System Settings to manage startup behavior. |
| Battery Detective | Review current sleep blockers and last night’s recorded charge changes and wake events. |
| Privacy Dashboard | Audit app requests, available privacy decisions, startup jobs and extensions. Open [browser privacy controls](system-care.md). |
| System Monitor | Check system load, inspect active apps, turn on the [menu bar](menu.md) or open [Maintenance](system-care.md). |

## Finding and protecting files

Use **⌘K** or the magnifying glass next to the wordmark to find any tool. Try `cargo`, `rollback` or `google drive`. Use the arrow keys and Return to open a result, or Escape to cancel. The launcher uses the same navigation as the sidebar. Finish reviewing a selection before leaving a tool.

Use **⌘F** in a standard scan report. Every word must appear in the path or the type. Case and accents are ignored. Matching one duplicate shows all copies in its group. A temporary index stores up to 4 MiB of normalized keys and row offsets on the first search. Additional rows are checked directly. Refinements reuse matching positions. Clearing the field or replacing the report drops the index. Space Explorer can separately track folder changes for up to two minutes.

Use **Exclusions → Add Paths** on a cleanup screen or right-click a result to protect a file, app or folder. Matching paths, descendants and containing folders stay visible but locked. Adding a rule clears affected selections. Remove a rule in Exclusions to allow selection again. Paths are stored locally, match without regard to case, and need updating if a file is renamed or moved. Add related app data separately. These rules cover desktop cleanup moves to Trash, iCloud download removal and quarantine isolation. They also disable **Scan** for protected folders in growth plans. They do not hide items from scans or CLI reports, or control Docker, direct cloud operations, updates or system maintenance.

## Space Explorer

Choose a folder and scan, then switch between **List** and **Map**. Both include hidden entries. Select a tile to see the path and logical size. Use **Explore** to open a folder and **⌘[** to return to the previous report. Empty or unmeasured entries appear only in List. The [map guide](treemap.md) explains page sizes and percentages.

Choose **Find large files** to run a fresh scan of that folder in Large Files. Review the results there. The two tools have different scopes, and the map preselects nothing for removal.

On a large local APFS folder, **Rescan** can reuse unchanged folder measurements for two minutes after the original scan. A temporary filesystem event stream tracks changed top-level names. Leaving the tool releases the index. No embedding model, permanent database or login service is involved. Use **Full Scan** after permissions change, during heavy writes or when recent changes may be missing. See [incremental indexing](space-index.md) for limits and fallback behavior.

## Duplicates and photos

**Exact files** groups nonempty files by size. Files larger than 8 KiB get a first and last 4 KiB comparison before full SHA-256 hashing. Smaller candidates are hashed once. **Select extra copies** keeps at least one unchecked file in each displayed group. It favors locked copies and otherwise keeps the first unchecked path. Check the paths yourself. Identical data can have different metadata, resource forks or roles in a project.

Choose **Similar photos → Scan Photos** for exported JPEG, PNG or HEIC/HEIF images. The app compares small thumbnails locally. Open a preview before choosing which versions to remove and keep at least one per group. Similarity can miss edits or group different images together. The [photo guide](photos.md) covers file limits and exclusions, including managed Photos libraries.

## System Junk and Uninstaller

Quit affected apps and check full paths. Standard System Junk locations can contain offline content, build tools and expensive downloads. In **Deep cleanup**, choose a source and select **Scan**. Supported app caches are reviewed one at a time. Mail downloads and the current user’s local Trash are for inspection in Finder only.

**Uninstaller → Installed** lists top-level apps in `/Applications` and `~/Applications`. Select an app to inspect optional data matching its exact bundle identifier in Caches, Logs, Application Support, Preferences and Saved Application State. Keep data used by other versions of the app.

Use **Leftovers → Scan** to look for matching identifiers in multiple Library locations. The app checks standard installation folders, running apps, Spotlight and Launch Services. An unindexed installation or disconnected disk can still own the data. Only eligible caches and logs can move to Trash from this view. Review [leftovers and deeper cleanup](deep-clean.md) for the checks and limits.

## Developer Cleanup

Each **Rust builds** result represents a Cargo workspace’s entire `target` directory. Moving it to Trash includes every file inside. Lightning McClean requires a neighboring `Cargo.toml` and a `target/.rustc_info.json` marker at discovery and again before removal. [Cargo stores compiled binaries and intermediate files there](https://doc.rust-lang.org/cargo/reference/build-cache.html). Keep binaries you still use and any manually saved files. The next build recreates the required outputs and can take longer.

Each result shows its project and relative path. **Select shown** adds the unlocked rows matching your filters. **Deselect shown** leaves hidden selections alone. Check the hidden count and review all paths before confirming. After a batch, the remaining rows stay available and successful moves drop out of the list. If verification fails, review the changed rows and retry the other items. **Rescan** (⌘R) discovers new files and unlocks items that pass the new scan. Canceling a rescan preserves the previous report.

While Developer Cleanup stays open, Projects and AI models keep separate results and filters in memory. Switching tabs clears checkboxes. Changing the workspace or leaving Developer Cleanup releases those reports.

Select **Projects** and choose a workspace. Review Node dependencies, Rust targets, Python virtual environments and bytecode, and supported Next.js and Swift builds. Detection requires project or artifact markers. The age filter uses the most recent modification within each result. Even an old folder may still be needed. The scanner skips hidden project trees, vendor folders and unrecognized targets. No files are preselected. Quit builds first and review the full path. Any local modifications inside the selected folder move to Trash too.

**AI models** checks Hugging Face model repositories with local blobs and LM Studio GGUF files under their default user cache paths. It leaves shared Ollama blobs alone. **Docker** queries only a local engine socket when you click Check Docker. The Docker CLI must be installed. After confirmation, Lightning McClean rechecks the dangling ID and uses [docker image rm](https://docs.docker.com/reference/cli/docker/image/rm/) with `--no-prune` and no force flag. This is permanent. Tagged images, containers and volumes are outside this workflow.

**Environments → Check** inventories supported Rust, Python, Node.js, Apple and Android installations. Use the original manager to change them. **Model files** compares local model payloads across Ollama, Hugging Face and LM Studio. **Verify matches** reads the sampled candidates in full to confirm SHA-256 matches. Even identical payloads may be required by different apps. See [developer environments and model files](environments.md).

## Storage Time Machine

Start with **Choose Folder…**, then **Take Snapshot**. Use **Folders** to revisit a saved location. Repeat later and choose two dates to see size changes. History starts at the first capture. Each sample includes logical bytes by immediate child, free space on the containing volume and skipped counts. Renames can look like a removal and an addition. Snapshots are size records only. They cannot recover files.

The single-threaded Rust walk skips offline entries and nested volumes, never follows links and reads no file contents. It retains the 512 largest entries plus a combined remainder. When either snapshot has a remainder, only names present in both lists are compared individually. Scans time out after two minutes. Choose a smaller local folder for more detail. The last 30 records across all folders are stored in `~/Library/Application Support/McClean/storage.json`. Use **Folders → Clear All History** to remove snapshots and pending alerts. Growth rules remain in place. Disable tracking separately to stop future samples.

One local folder can be tracked independently of updates. Its optional user agent `org.mcclean.storage` invokes the same short-lived helper at half past the hour while signed in, checks idle conditions and attempts at most one scheduled scan per day. A manual snapshot that day also counts. The agent stores the selected path in its plist and daily status under Application Support. Disable the schedule before moving Lightning McClean. macOS may limit folder access for the helper even when manual scans succeed.

To catch changes automatically, use **Growth Rules** to set a threshold for the whole folder or a named top-level item and choose a review tool. The latest two snapshots of that folder can trigger an alert if both are complete. Look for the alert in Overview and Storage Time Machine. **Review Plan** shows the largest matching increases. **Scan** starts a fresh inspection. A rule never selects or removes files, and scheduling is separate. See [growth alerts and cleanup rules](automation.md).

## Battery, privacy and menu bar

**Battery Detective** reads `pmset -g assertions` for live sleep requests. Last night streams `pmset -g log` for yesterday at 8 PM through 8 AM today or the present, whichever comes first. It shows the first and last available charge readings, wake records and longest reported request per process. Overlapping requests, missing events, repeats, charging and log format changes limit interpretation. It does not measure per-app battery usage or store raw logs.

**Privacy Dashboard** reads top-level app declarations, local launch job plists and accessible extension metadata for common Chromium profiles, Firefox and Safari. App requests and installed extensions do not establish granted access or activity. Decisions attempts a read-only query of the current user’s privacy database, limited to 5,000 records. macOS may block it or change the schema. Use System Settings to verify and manage permissions. No privacy settings are written.

Under **Privacy Dashboard → Browser Data**, choose a browser and data category. **Check profiles** looks for local store names in supported browsers. Use the browser’s own settings to choose the profile, time range and data to clear. Clearing cookies can sign you out, and synced changes may affect other devices. Lightning McClean leaves browser databases untouched.

Enable **System Monitor → Show in menu bar**. Closing an idle window can hand off to a smaller menu process. Click the lightning bolt to inspect storage, CPU and memory trends, thermal state, battery and accessory readings, network traffic, health checks, external drives, protection and update status. Close files on all volumes of a disk before confirming ejection. Passive network rates use local counters. **Test speed…** requires confirmation and can transfer significant internet data. Sampling stops when the menu closes. Quit Lightning McClean to exit.

Use **System Monitor → Resource Detective** to compare current and peak CPU, memory, wakeups or network readings for visible apps. Samples stay in memory while the panel is active. Helper processes and missing counters can affect the results. See the [menu and Resource Detective guide](menu.md).

**System Monitor → Maintenance** lists macOS Time Machine local snapshots on the startup disk. Thinning them **permanently removes local restore points**. Check an external backup first. These backups are separate from Lightning McClean’s folder size history. The DNS and periodic maintenance options let you copy commands for manual review in Terminal. See [browser data and system maintenance](system-care.md) before proceeding.

## Protection

Open **Protection**, choose a folder and select **Scan**. Inspect the paths in Finder without opening suspicious files. A rule match can be a false positive. A result with no matches covers only the accessible files and rules checked. Links, other volumes, offline placeholders, unreadable files, timeouts and oversize files limit coverage.

The Rust scanner compiles local, system-owned XProtect YARA rules on demand and checks nonempty files up to 256 MiB. Missing or incompatible rules cause an error. On macOS it also checks small ZIP, TAR and single-stream gzip archives by content, including one nested level. The CLI accepts individual files and offers a separate [local ClamAV scan](second-engine.md). An archive finding applies to the entire file. See [archive limits and quarantine](protection.md) for skipped entries and size limits. Lightning McClean ships no Apple signatures and covers only part of [Apple’s malware protection](https://support.apple.com/guide/security/sec469d47bd8/web).

Choose **Quarantine → Isolate** for one eligible match in Downloads, Desktop or Documents. The file moves into an owner-only store on the same volume. Avoid synced locations because moves can propagate. Isolation does not stop a running process or free disk space. Use **Quarantine → Restore** only for a trusted file. Keep the quarantine folder and recovery records intact. Restored files have execute permissions disabled.

**Watch Downloads** watches the top-level Downloads directory while the app runs. After four quiet seconds it checks recent changes. It can miss in-place writes and nested changes. **Auto-isolate new downloads this session** requires separate confirmation each session and applies only to eligible new matches directly in Downloads. Other findings require review. Neither setting blocks launches.

### Optional background file monitor

**Protection → Background file monitor** installs a user launch agent at `~/Library/LaunchAgents/org.mcclean.file-monitor.plist`. It remains active while signed in, even with the main window closed. Enabling it replaces the foreground Downloads watcher. Disable it before moving the app. If macOS blocks the job, check Login Items and the last heartbeat shown under Protection.

The helper requests [file events](https://developer.apple.com/documentation/coreservices/kfseventstreamcreateflagfileevents) rooted at `/`. Choose a scope when enabling the monitor. Turn it off and back on to change scopes.

- **Focused** checks executable files, common script, document and archive types, installers, files in Downloads, app executable directories and launch jobs. Existing registrations continue to use this scope.
- **All File Types** also considers changes to other accessible regular files, including files without extensions. This can increase CPU and disk activity during builds. When the queue fills, focused items take priority. Each file is limited to 256 MiB. The monitor skips its own state directory and device paths.

After a change the helper batches events for 1.5 seconds and sends up to 512 paths with an estimated total size up to 256 MiB to the Rust scanner. Its in-memory queue holds at most 2,048 paths. The scanner reuses compiled rules until six quiet seconds or 60 batches. A 60-second watchdog limits each batch. The monitor stores counts and the most recent 100 matching paths and rule names in `~/Library/Application Support/McClean`. It requests attention on a match and opens Lightning McClean for review if closed. Clearing match history does not remove any matched files.

The background monitor detects changes **after a write** within the signed-in user’s access. It never moves files or blocks launches. Events may coalesce, arrive late or be dropped. Permissions, scope filters, file size, scan timeouts and changes between events limit coverage. The separate [Endpoint Security developer experiment](endpoint.md) is excluded from the app and CLI. Live execution control would require a privileged host, Apple approval and user authorization.

## Updates

**App & CLI Updates → Check for updates** contacts package registries and the supported apps’ publishers. Checks can expose package names, application versions and the network address to those services. Select individual updates, then choose **Review updates**. The **Tools** menu includes Homebrew refresh, doctor, cleanup preview, the last daily report and the Mac App Store. Lightning McClean does not update itself.

| Source | Eligibility and installation |
| --- | --- |
| [Homebrew](https://docs.brew.sh/Manpage) | Unpinned formulae and casks reported by brew. Automatic formula upgrades require homebrew/core. Automatic cask upgrades require a checksum and simple .app artifacts from homebrew/cask. Running target apps are skipped when identified. |
| [Global npm](https://docs.npmjs.com/getting-started/updating-local-packages/) | Review the wanted stable version manually or opt into eligible public registry patch updates in Schedule. Installation skips lifecycle scripts. Tools that need postinstall setup may require manual work. Lightning McClean excludes npm, node and corepack. |
| [Standalone](https://sparkle-project.org/documentation/sparkle-cli/) | Top-level apps in Applications with a valid Apple-anchored signature, HTTPS Sparkle feed and EdDSA key. The helper skips detected Homebrew and App Store targets, running apps at installation, and major upgrades. Other apps need their native updater. |
| [Publisher releases](vendors.md) | Select installed copies of Chrome, Firefox, KeePassXC, Obsidian, Signal or Visual Studio Code and choose **Check selected**. These optional online comparisons are advisory. Install through the app’s updater or its original package manager. |

Lightning McClean looks for brew and npm under `/opt/homebrew/bin` and `/usr/local/bin`. It does not source shell profiles or manage individual project dependencies. Review changes carefully. Updating system tools and shared dependencies can disrupt active work. Pausing an item excludes direct scheduled installation, but dependency resolution by a package manager may still change it.

[**Schedule**](automatic-updates.md) creates a per-user launch agent at `~/Library/LaunchAgents/org.mcclean.daily-updates.plist`. The helper checks hourly from noon through 11 PM while signed in, performs at most one completed check per local day, stores a report in `~/Library/Application Support/McClean/last-update.txt` and exits. Leave all installation options unchecked for reports only. Homebrew refresh has a separate checkbox. Enabling an installation source applies to all its eligible updates except paused entries. Turn the schedule off before moving or removing the app. The latest report includes installed package names and versions. Run `"build/Lightning McClean.app/Contents/MacOS/daily-updates" --preview` to check the live sources without installing updates, saving a report or registering a job.

### Intelligent maintenance

Scheduling defaults to waiting for five idle minutes, AC power, Low Power Mode off and no recognized build tools. Lightning McClean checks again between automatic installs. Detection uses process names and may miss custom builds or defer for idle build tools. In-progress installers can finish. Manual actions run immediately. Save an older noon-only schedule again to adopt hourly retries. A day without an eligible interval produces no new report. Scheduled storage always uses the idle checks.

### Update rollback

Lightning McClean attempts a local copy-on-write clone before installing supported signed Sparkle apps and eligible, simple Homebrew app casks. A failed backup stops that protected install. Normally up to five recent restore points are retained across apps in `~/Library/Application Support/McClean/Restore Points`. Older backups are rotated on later updates. They can consume space as the originals change.

After an update fails or causes problems, quit the app and use **App & CLI Updates → Restore**. Lightning McClean checks signatures, bundle identity and signing team, then swaps on the same volume and moves the displaced bundle to Trash. It can also restore a missing bundle. An unverifiable existing bundle, a changed signing team or insufficient permissions can block recovery. Pause auto-updates before restoring. Old code can have security issues or incompatible data. The feature leaves app data and Homebrew receipts unchanged. It does not roll back CLI packages, complex casks or apps updated outside Lightning McClean.

## Direct cloud accounts

Use **Cloud Accounts** only to browse Google Drive, Dropbox or OneDrive directly. For files already visible in Finder, start with **Cloud Cleanup** below. Neither workflow needs a Lightning McClean account.

Choose a provider, then **Connect** or **Add Account**. The optional [rclone](https://rclone.org/commands/rclone_config_create/) connector runs on demand. Install it with Homebrew from the app or provide it in `/opt/homebrew/bin` or `/usr/local/bin`. Enter a local nickname and choose the intended identity in the browser. Each account uses its default drive. Switch identities with the account picker and choose **Refresh**. Some managed accounts may need administrator consent.

The connector stores OAuth credentials in owner-only files under `~/Library/Application Support/McClean/Accounts` outside Keychain. **Disconnect** removes the selected local configuration. Revoke the grant in provider settings to invalidate it.

Search filters the current folder. To go deeper, clear your selection and choose **Search Subfolders**. A metadata scan covers up to 12 levels and rejects listings over 10,000 files or 8 MiB. Duplicate candidates need distinct IDs, matching sizes and a supported provider hash. Some providers supply no usable hash. Review [cloud search and duplicate limits](cloud.md) before relying on the results.

Open a hit’s parent folder to select a file for removal. The app checks remote IDs and fresh metadata. Remote deletion can affect synced devices and collaborators. Google Drive requests Trash. Recovery depends on account policy and provider. A batch can partially succeed, and files may change after the final check. This tool never deletes folders.

## Cloud files

Cloud Cleanup reads Finder metadata under `~/Library/Mobile Documents/com~apple~CloudDocs` and `~/Library/CloudStorage`. Other services, including Google Drive, Dropbox and OneDrive, need a locally visible sync folder in CloudStorage. This Finder-based view is separate from Cloud Accounts. Files outside the visible sync tree, hidden files, unenumerated directories and many packages are excluded. The size filter defaults to 50 MB. Online-only file sizes are logical cloud sizes. Duplicate detection reads local copies only and skips files marked dataless by macOS.

- **Remove downloads only** is the iCloud default. The app checks that each file is uploaded, current, conflict-free and unchanged, then requests [local eviction](https://developer.apple.com/documentation/foundation/filemanager/evictubiquitousitem(at:)). If macOS cannot verify sync or refuses eviction, Lightning McClean skips that file. This mode never falls back to Trash.
- **Move Synced Files to Trash** is available when **Remove downloads only** is off. The confirmation lists all selected paths. It can remove files across devices and from shared folders. Recovery and online-only operations depend on the provider. On third-party drives, moving files to Trash is the only available removal action. To keep their cloud copies, use the provider’s Finder controls.

## Limits and recovery

- Quit affected apps first. Selected folders move with **all** their contents. macOS may request access to chosen locations. Review the skipped count. Missing permissions, offline items and links can limit coverage. Avoid running with sudo.
- Large Files and Duplicates omit hidden entries, hard-linked files, many packages, the user Library and several system locations. The scanner avoids following symbolic links and skips nested filesystems. Recursive item snapshots include internal symlink metadata. Partially measured folders are locked.
- Before standard cleanup moves, the app rechecks metadata snapshots. Exact duplicate checks rehash groups including retained copies. The app also checks top-level identities before individual moves. These checks cannot eliminate concurrent changes. A batch can partially succeed. Back up important files and avoid scanning untrusted or actively changing directories.
- Use Finder’s Trash to recover local files when available. Lightning McClean never empties it. Reported sizes are logical bytes and can differ greatly from reclaimed space because of APFS clones, compression, sparse files and shared data.
- Lightning McClean does not provide privileged package removal or subscription management. The independent implementation has a different coverage profile from CleanMyMac.

## Terminal and coding agents

All scans run without a window or desktop installation. Use `mcclean open` by itself to open or focus the desktop app. That shortcut passes no files or scan results.

Build with `make cli`. Try `./target/release/mcclean space "$HOME/Downloads" --limit 10` or `./target/release/mcclean schema --json` to discover commands. Use `smart --all` for the [unified report](cli-smart.md) or `smart` for cleanup only. Try `mcclean clean --developer . --dry-run` before choosing [interactive cleanup](terminal-cleanup.md). The CLI’s `space` command measures the folder afresh. See the [terminal guide](cli.md) for installation, output limits, verification and the JSON contract.

For a coding agent, use the CLI directly or configure the optional [MCP server](mcp.md) with one trusted project as `--root`. The server returns summaries by default. Relative paths, hashing and local malware checks require separate launch options. An agent or model provider may retain results, so review access before enabling the integration. The server provides a preview only. Direct CLI access can change CLI settings or move specifically confirmed items to Trash.

## Security

See [SECURITY.md](../SECURITY.md) for the reporting process and trust assumptions. Keep backups and review selections before any removal or update.

## License and provenance

[MIT](../LICENSE). Independent implementation, unaffiliated with MacPaw. [Reference notes](reference.md) describe the public CleanMyMac X workflows and the locally inspected version. Lightning McClean uses original artwork with macOS system controls and symbols. The command-line updater source in vendor/sparkle-cli comes from Sparkle 2.11.1 under its [upstream license](../vendor/sparkle-cli/LICENSE).

The scanner links [YARA](YARA-LICENSE.txt) under its BSD license. The build uses the Rust yara crate with a pinned static build of YARA 4.6.0. No separate antivirus daemon is required.
