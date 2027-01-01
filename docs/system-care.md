# Browser data and system maintenance

These tools run only when requested. They do not install a service, require a Lightning McClean account or send reports to a server.

## Browser data

Open **Privacy Dashboard → Browser Data**, choose a browser and select **History**, **Site data**, **AutoFill** or **Sessions**.

- **Check profiles** looks for standard local stores by file name in Chrome, Edge, Brave, Chromium and Firefox. It inspects at most 512 top-level entries per browser under Application Support. It does not open the databases or list session contents. A file can be empty or serve multiple purposes. Custom paths, offline items and inaccessible profiles can be missed.
- **Open** sends the selected browser its internal settings link when available. Some browsers decline settings links from other apps. Use **Copy link** and paste it in the address bar or follow the on-screen menu instructions. For Safari, open the browser and follow the menu instructions. The app leaves Safari’s protected stores alone.
- Choose the intended profile, time range and individual categories in the browser itself. Save unsent work and tabs before ending sessions. Clearing cookies can sign you out of websites. Synced removal may affect other devices. Lightning McClean does not directly edit profile files, close browser windows or read saved credentials.

See the browser-specific instructions for [Safari website data](https://support.apple.com/guide/safari/manage-cookies-sfri11471/mac), [Chrome browsing data](https://support.google.com/chrome/answer/2392709), [Firefox history](https://support.mozilla.org/en-US/kb/delete-browsing-search-download-history-firefox) and [Edge browsing data](https://support.microsoft.com/en-us/edge/view-and-delete-browser-history-in-microsoft-edge).

## System maintenance

Open **System Monitor → Maintenance**. These operations are separate from background monitoring and scheduled updates.

### Time Machine snapshots

**Check snapshots** reads dates for the startup disk with `tmutil listlocalsnapshotdates /`. This inventory concerns macOS [Time Machine local backups](https://support.apple.com/guide/mac-help/back-up-files-mh35860/mac). Storage Time Machine in Lightning McClean records size changes separately.

macOS normally frees space automatically. If space is urgently needed and you have a current external backup, choose a target of 1, 5 or 10 GB and review the confirmation. Thinning **permanently removes local restore points**. It cannot be undone. The app rechecks the inventory and refuses to proceed on stale, empty or unrecognized results. It requests low-urgency thinning on the startup disk with `tmutil thinlocalsnapshots / BYTES 1`, then refreshes the list. Time Machine chooses the snapshots and the amount reclaimed can vary.

For per-snapshot management, open [Disk Utility](https://support.apple.com/guide/disk-utility/view-apfs-snapshots-dskuf82354dc/mac) and select **View → Show APFS Snapshots**. Choose the data volume. Other snapshot types may be present, including system update snapshots. An unavailable inventory or a failed request can indicate a permissions limitation. Review the current state in Disk Utility before retrying.

### DNS and periodic tasks

Use a DNS refresh only for stale lookups. Flushing the directory service cache affects other lookups too. On systems with the `periodic` utility, you can also review daily, weekly or monthly maintenance commands. These scripts may rotate logs and permanently remove temporary data. The option is unavailable on systems without the utility.

**Copy and Open Terminal** replaces the clipboard with the displayed command and opens the system Terminal app. The user reviews and runs it there. Lightning McClean never automatically pastes or executes administrator commands, requests a password or grants itself more privileges.

## Verification

`tests/CareTests.swift` exercises browser destinations, fixed command choices, date parsing and snapshot revalidation using synthetic input. It does not control browsers, change caches or alter backups. Validate any real thinning requests on a disposable system with a current backup.
