# McClean 0.4.2

**Release candidate for macOS 14 and later.** Build locally from source. Public Developer ID signing and notarization are pending. See the [review findings](docs/audit.md), [release checklist](docs/release.md), [changes](CHANGELOG.md) and [contributor guide](CONTRIBUTING.md).

McClean is a local macOS storage cleaner with a Rust scanner and a SwiftUI desktop app. No McClean account, telemetry or subscription. Scans run locally. User defaults hold the last Smart Scan date, menu bar and Downloads preferences, and selected history folder. Update checks contact installed package managers and app publishers. Direct cloud access requires provider sign-in. Background jobs are opt-in.

[Local benchmark results](docs/benchmark.md) compare McClean with CleanMyMac 5, CleanMyMac X and Mole. The [combined background test](docs/background.md) measures CPU time and memory with optional services active. The [reproduction script](scripts/benchmark.py) uses generated files.

## Run

Build on macOS with a recent Xcode toolchain including Clang and libclang, Rust stable (edition 2024), Cargo, Python 3 and Make. The deployment target is macOS 14. The build uses the current CPU architecture and a local ad hoc signature. The first build fetches the pinned Sparkle and YARA releases from GitHub and checks both SHA-256 digests before extraction.

```sh
make run
```

Open `build/McClean.app` directly after building. You can drag it into Applications. This build has no Developer ID signature or notarization. Run `make check` for Rust integration tests, native integration tests, type checking, formatting checks and Clippy. The default tests simulate the final move. To exercise macOS Trash with one generated fixture, run `build/tests/native --exercise-trash` after the checks. It attempts to restore the fixture for teardown.

## What to try

Start with **Smart Scan**. Nothing is checked initially. Filter by category, use the magnifying glass to inspect a location in Finder, then check only the items you recognize. Review Selection lists all selected paths, even if a filter has hidden some rows. Cancel returns to the list.

| Tool | Scope |
| --- | --- |
| Smart Scan | System Junk plus installer files and downloads of at least 50 MB directly inside Downloads. |
| System Junk | Visible entries in user Caches, Logs, Xcode DerivedData and iOS DeviceSupport. These can include offline content, build tools and expensive downloads. |
| Large Files | Chosen folder, defaulting to Downloads. Filter by minimum size and modification age above or below 180 days. |
| Duplicates | Groups nonempty files by size, then 8 KiB prefix and full SHA-256. “Select extra copies” keeps the first path in each displayed group. Check the paths yourself. Identical data can have different metadata, resource forks or roles in a project. |
| Cloud Cleanup | Inventory iCloud Drive and third-party folders synced into Finder. Find large files, online-only files and local duplicates. |
| Protection | Scan a folder using the YARA rules installed with XProtect. Optionally watch Downloads while McClean is open. |
| Cloud Accounts | Sign in to Google Drive, Dropbox or OneDrive via the optional rclone connector. Browse cloud folders without syncing them. |
| App & CLI Updates | Check Homebrew casks and formulae, global npm tools and supported standalone Sparkle apps. Configure daily checks and per-source upgrades. |
| Uninstaller | Top-level apps under /Applications and ~/Applications. Optional data matches the exact bundle ID in user Caches, Logs, Application Support, Preferences and Saved Application State. IDs do not prove ownership. Keep data used by other versions of the app. |
| Space Explorer | Read-only folder breakdown including hidden entries, with drill-down and Finder reveal. |
| Startup Items | Lists user and local launch agent and daemon plists. Open Login Items in System Settings to manage startup behavior. |
| Developer Cleanup | Inspect generated project folders, downloaded models and dangling local Docker images. |
| Storage Time Machine | Compare two snapshots of the same folder and see which entries grew, shrank, appeared or disappeared. |
| Update Rollback | Restore a previous signed app bundle from App & CLI Updates → Restore. |
| Intelligent maintenance | Scheduled updates can wait for idle time, AC power and a break in builds. |
| Battery Detective | Review current sleep blockers and last night’s recorded charge changes and wake events. |
| Privacy Dashboard | Audit app requests, available privacy decisions, startup jobs and browser extensions. |
| System Monitor | Storage, estimated RAM use, recent CPU activity and the optional menu bar companion. |

## Developer Cleanup

**Rust builds** are the contents of a Cargo workspace’s `target` directory. McClean requires a neighboring `Cargo.toml` and a `target/.rustc_info.json` marker at discovery and again before removal. [Cargo stores compiled binaries and intermediate files there](https://doc.rust-lang.org/cargo/reference/build-cache.html). Keep binaries you still use and any manually saved files. The next build recreates the required outputs and can take longer.

Each result shows its project and relative path. **Select shown** adds the unlocked rows matching your filters. **Deselect shown** leaves hidden selections alone. Check the hidden count and review all paths before confirming. After a batch, the remaining rows stay available and successful moves drop out of the list. If verification fails, review the changed rows and retry the other items. **Rescan** (⌘R) discovers new files and unlocks items that pass the new scan. Canceling a rescan preserves the previous report.

While Developer Cleanup stays open, Projects and AI models keep separate results and filters in memory. Switching tabs clears checkboxes. Changing the workspace or leaving Developer Cleanup releases those reports.

Select **Projects** and choose a workspace. Review Node dependencies, Rust targets, Python virtual environments and bytecode, and supported Next.js and Swift builds. Detection requires project or artifact markers. The age filter uses the most recent modification within each result. Even an old folder may still be needed. The scanner skips hidden project trees, vendor folders and unrecognized targets. No files are preselected. Quit builds first and review the full path. Any local modifications inside the selected folder move to Trash too.

**AI models** checks Hugging Face model repositories with local blobs and LM Studio GGUF files under their default user cache paths. It leaves shared Ollama blobs alone. **Docker** queries only a local engine socket when you click Check Docker. The Docker CLI must be installed. After confirmation, McClean rechecks the dangling ID and uses [docker image rm](https://docs.docker.com/reference/cli/docker/image/rm/) with `--no-prune` and no force flag. This is permanent. Tagged images, containers and volumes are outside this workflow.

## Storage Time Machine

Choose **Folders → Choose Folder** and take a snapshot. Repeat later and choose two dates to see size changes. History starts at the first capture. Each sample includes logical bytes by immediate child, free space on the containing volume and skipped counts. Renames can look like a removal and an addition. Snapshots are size records only. They cannot recover files.

The single-threaded Rust walk skips offline entries and nested volumes, never follows links and reads no file contents. It retains the 512 largest entries plus a combined remainder. When either snapshot has a remainder, only names present in both lists are compared individually. Scans time out after two minutes. Choose a smaller local folder for more detail. The last 30 records across all folders are stored in `~/Library/Application Support/McClean/storage.json`. Clear them from Folders. Disable tracking separately to stop future samples.

One local folder can be tracked independently of updates. Its optional user agent `org.mcclean.storage` invokes the same short-lived helper at half past the hour while signed in, checks idle conditions and attempts at most one scheduled scan per day. A manual snapshot that day also counts. The agent stores the selected path in its plist and daily status under Application Support. Disable the schedule before moving McClean. macOS may limit folder access for the helper even when manual scans succeed.

## Battery, privacy and menu bar

**Battery Detective** reads `pmset -g assertions` for live sleep requests. Last night streams `pmset -g log` for yesterday at 8 PM through 8 AM today or the present, whichever comes first. It shows the first and last available charge readings, wake records and longest reported request per process. Overlapping requests, missing events, repeats, charging and log format changes limit interpretation. It does not measure per-app battery usage or store raw logs.

**Privacy Dashboard** reads top-level app declarations, local launch job plists and accessible extension metadata for common Chromium profiles, Firefox and Safari. App requests and installed extensions do not establish granted access or activity. Decisions attempts a read-only query of the current user’s privacy database, limited to 5,000 records. macOS may block it or change the schema. Use System Settings to verify and manage permissions. No privacy settings are written.

Enable **System Monitor → Show in menu bar** for a companion that stays open after closing the window. Open it for two quick CPU samples, storage and memory estimates, low space and protection alerts, the last update summary, and links to tools. Quit McClean to exit. The main app samples metrics only on the active Overview and System Monitor pages. Developer scans, privacy audits and battery reports start on demand. No new continuous polling service is required for these features.

## Protection

Open **Protection**, choose a folder and select **Scan**. Review possible matches in Finder without opening suspicious files. Files inside app bundles are locked for review. A rule match can be a false positive. A clean result is limited to accessible, nonempty files up to 256 MiB and the rules available on this Mac. Compressed archives are not unpacked. Links, other volumes, offline placeholders, unreadable files, timeouts and oversize files are skipped.

The Rust process compiles the local system-owned XProtect.yara file on demand, then exits after an on-demand scan. The background monitor can reuse a worker during bursts. If this file is absent or incompatible the scan fails. McClean does not distribute Apple signatures, change security settings, or replicate every component of [Apple’s malware protection](https://support.apple.com/guide/security/sec469d47bd8/web). The XProtect status display uses the system command when available.

**Watch Downloads** watches the top-level Downloads directory for entry changes. After four quiet seconds it checks recently changed files and reports possible matches inside McClean. It can miss in-place writes and nested changes. It stops when the app exits. It does not intercept launches, quarantine files automatically or remove running infections. Smart Scan remains a storage scan.

### Optional background file monitor

**Protection → Background file monitor** installs a user launch agent at `~/Library/LaunchAgents/org.mcclean.file-monitor.plist`. It remains active while signed in, even with the main window closed. Enabling it replaces the foreground Downloads watcher. Disable it before moving the app. If macOS blocks the job, check Login Items and the last heartbeat shown under Protection.

The helper requests [file events](https://developer.apple.com/documentation/coreservices/kfseventstreamcreateflagfileevents) rooted at `/`. It filters for executable files, common script and document types, installers, files in Downloads, app executable directories and launch jobs. After a change it batches events for 1.5 seconds and sends up to 512 paths to the Rust scanner. Its in-memory queue holds at most 2,048 paths. The scanner reuses compiled rules until six quiet seconds or 60 batches. A 60-second watchdog limits each batch. The monitor stores counts and the most recent 100 matching paths and rule names in `~/Library/Application Support/McClean`. It requests attention on a match and opens McClean for review if closed. Clearing match history does not remove any matched files.

This is detection **after a write** within the signed-in user’s access. Events may coalesce, arrive late or be dropped. Permissions, scope filters, file size, scan timeouts and changes between events limit coverage. There is no pre-execution denial, automatic remediation, privileged system service or coverage guarantee. [Apple Endpoint Security](https://developer.apple.com/documentation/endpointsecurity/es_new_client(_:_:)) requires a separately approved entitlement and user authorization. This build has neither an Endpoint Security client nor that entitlement.

## Updates

**App & CLI Updates → Check for Updates** contacts package registries and the supported apps’ publishers. Checks can expose package names, application versions and the network address to those services. The Tools menu includes Homebrew refresh, doctor, cleanup preview, the last daily report and the Mac App Store. McClean does not update itself.

| Source | Eligibility and installation |
| --- | --- |
| [Homebrew](https://docs.brew.sh/Manpage) | Unpinned formulae and casks reported by brew. Automatic formula upgrades require homebrew/core. Automatic cask upgrades require a checksum and simple .app artifacts from homebrew/cask. Running target apps are skipped when identified. |
| [Global npm](https://docs.npmjs.com/getting-started/updating-local-packages/) | Review-only updates to the registry’s wanted stable version. Installation skips lifecycle scripts. Tools that need postinstall setup may require manual work. McClean excludes npm, node and corepack. |
| [Standalone](https://sparkle-project.org/documentation/sparkle-cli/) | Top-level apps in Applications with a valid Apple-anchored signature, HTTPS Sparkle feed and EdDSA key. The helper skips detected Homebrew and App Store targets, running apps at installation, and major upgrades. Other apps need their native updater. |

McClean looks for brew and npm under /opt/homebrew/bin and /usr/local/bin. It does not source shell profiles or manage individual project dependencies. Review changes carefully. Updating system tools and shared dependencies can disrupt active work. Pausing an item excludes direct scheduled installation, but dependency resolution by a package manager may still change it.

**Schedule** creates a per-user launch agent at `~/Library/LaunchAgents/org.mcclean.daily-updates.plist`. The helper checks hourly from noon through 11 PM while signed in, performs at most one completed check per local day, stores a report in `~/Library/Application Support/McClean/last-update.txt` and exits. Leave all installation options unchecked for reports only. Homebrew refresh has a separate checkbox. Enabling an installation source applies to all its eligible updates except paused entries. Turn the schedule off before moving or removing the app. The latest report includes installed package names and versions. Run `build/McClean.app/Contents/MacOS/daily-updates --preview` to check the live sources without installing updates, saving a report or registering a job.

### Intelligent maintenance

Scheduling defaults to waiting for five idle minutes, AC power, Low Power Mode off and no recognized build tools. McClean checks again between automatic installs. Detection uses process names and may miss custom builds or defer for idle build tools. In-progress installers can finish. Manual actions run immediately. Save an older noon-only schedule again to adopt hourly retries. A day without an eligible interval produces no new report. Scheduled storage always uses the idle checks.

### Update rollback

McClean attempts a local copy-on-write clone before installing supported signed Sparkle apps and eligible, simple Homebrew app casks. A failed backup stops that protected install. Normally up to five recent restore points are retained across apps in `~/Library/Application Support/McClean/Restore Points`. Older backups are rotated on later updates. They can consume space as the originals change.

After an update fails or causes problems, quit the app and use **App & CLI Updates → Restore**. McClean checks signatures, bundle identity and signing team, then swaps on the same volume and moves the displaced bundle to Trash. It can also restore a missing bundle. An unverifiable existing bundle, a changed signing team or insufficient permissions can block recovery. Pause auto-updates before restoring. Old code can have security issues or incompatible data. The feature leaves app data and Homebrew receipts unchanged. It does not roll back CLI packages, complex casks or apps updated outside McClean.

## Direct cloud accounts

Choose **Cloud Accounts** and a provider. The optional [rclone](https://rclone.org/commands/rclone_config_create/) executable runs on demand. Install it with Homebrew from the app, or provide an existing installation under /opt/homebrew/bin or /usr/local/bin. Sign in using the browser. The default drive of one account per provider is supported. Some managed accounts may need administrator consent. McClean does not ask for your cloud password. The connector stores OAuth credentials in private configuration files under `~/Library/Application Support/McClean/Accounts` with owner-only access. They are not Keychain-encrypted. Disconnect removes local credentials. Revoke the authorization in your provider’s account settings to invalidate the grant.

The browser lists one folder at a time with the largest files first. Search applies to that folder. Direct removal requires a stable remote ID, an unambiguous listing and a fresh metadata check. [Remote deletion](https://rclone.org/commands/rclone_deletefile/) affects synced devices and potentially other users. Google Drive requests its Trash. Recovery depends on the provider and account policy. There is no guaranteed undo. A batch can partially succeed and a provider-side race after the last check remains possible. No folders are deleted by this tool.

## Cloud files

Cloud Cleanup reads Finder metadata under `~/Library/Mobile Documents/com~apple~CloudDocs` and `~/Library/CloudStorage`. Other services, including Google Drive, Dropbox and OneDrive, need a locally visible sync folder in CloudStorage. This Finder-based view is separate from Cloud Accounts. Files outside the visible sync tree, hidden files, unenumerated directories and many packages are excluded. The size filter defaults to 50 MB. Online-only file sizes are logical cloud sizes. Duplicate detection reads local copies only and skips files marked dataless by macOS.

- **Remove downloads only** is the iCloud default. The app checks that each file is uploaded, current, conflict-free and unchanged, then requests [local eviction](https://developer.apple.com/documentation/foundation/filemanager/evictubiquitousitem(at:)). If macOS cannot verify sync or refuses eviction, McClean skips that file. This mode never falls back to Trash.
- **Synced Trash** is a separate action with a confirmation listing all selected paths. It can remove files across devices and from shared folders. Recovery and online-only operations depend on the provider. Third-party drives support synced Trash only. To keep their cloud copies, use the provider’s Finder controls.

## Limits and recovery

- Quit affected apps first. Selected folders move with **all** their contents. macOS may request access to chosen locations. Review the skipped count. Missing permissions, offline items and links can limit coverage. Avoid running with sudo.
- Large Files and Duplicates omit hidden entries, hard-linked files, many packages, the user Library and several system locations. The scanner avoids following symbolic links and skips nested filesystems. Recursive item snapshots include internal symlink metadata. Partially measured folders are locked.
- Before moving anything, the app rechecks metadata snapshots and rehashes duplicate groups including retained copies. It also checks top-level identities before individual moves. These checks cannot eliminate concurrent changes. A batch can partially succeed. Back up important files and avoid scanning untrusted or actively changing directories.
- Use Finder’s Trash to recover local files when available. McClean never empties it. Reported sizes are logical bytes and can differ greatly from reclaimed space because of APFS clones, compression, sparse files and shared data.
- McClean does not provide privileged package removal, browser history cleaning or subscription management. The independent implementation has a different coverage profile from CleanMyMac.

## Read-only CLI

```sh
make
target/release/mcclean cleanup
target/release/mcclean developer "$HOME/Projects"
target/release/mcclean models
target/release/mcclean snapshot "$HOME/Downloads"
target/release/mcclean large "$HOME/Downloads" 100000000
target/release/mcclean duplicates "$HOME/Downloads"
target/release/mcclean space "$HOME/Projects"
target/release/mcclean malware "$HOME/Downloads"
target/release/mcclean cloud "$HOME/Library/Mobile Documents/com~apple~CloudDocs" 50000000
target/release/mcclean cloud-duplicates "$HOME/Library/Mobile Documents/com~apple~CloudDocs"
target/release/mcclean --help
```

Output is JSON with paths and scan statistics. The snapshot command uses top-level names and sizes. Avoid posting it publicly. The Rust binary has no command for deleting files. The Swift front end calls macOS FileManager after confirmation. The scanner runs as a separate process with at most four Rayon workers. Cancelling stops that process.

## Security

See [SECURITY.md](SECURITY.md) for the reporting process and trust assumptions. Keep backups and review selections before any removal or update.

## License and provenance

[MIT](LICENSE). Independent implementation, unaffiliated with MacPaw. [Reference notes](docs/reference.md) describe the public CleanMyMac X workflows and the locally inspected version. McClean uses original artwork with macOS system controls and symbols. The command-line updater source in vendor/sparkle-cli comes from Sparkle 2.11.1 under its [upstream license](vendor/sparkle-cli/LICENSE).

The scanner links [YARA](docs/YARA-LICENSE.txt) under its BSD license. The build uses the Rust yara crate with a pinned static build of YARA 4.6.0. No separate antivirus daemon is required.
