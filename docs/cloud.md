# Optional cloud accounts

Lightning McClean needs no account of its own. Use **Cloud Cleanup** to inspect synced files in Finder without installing a connector. Use **Cloud Accounts** only if you want to browse Google Drive, Dropbox or OneDrive directly, including files you have never synced to this Mac.

## Sign in with a provider

1. Open **Cloud Accounts** and choose the provider. The app detects rclone in `/opt/homebrew/bin` or `/usr/local/bin`. If it is missing, install it separately or review the Homebrew installation prompt in the app.
2. Choose **Connect** or **Add Account**, then enter a unique, local nickname. Choose the intended identity in the browser. Review the permissions rclone requests before granting access. Some managed accounts require administrator consent.
3. Use the account picker to switch identities. Each account uses the provider’s default drive. Existing single-account links appear as **Default** without a migration. Switching clears the folder, filter and selection. Choose **Refresh** to load a listing.

Nicknames are stored in local preferences. Each [rclone configuration](https://rclone.org/commands/rclone_config_create/) has its own owner-only file under `~/Library/Application Support/McClean/Accounts`. OAuth tokens can grant ongoing access. The files are outside Keychain. Keep them out of logs, screenshots and shared backups. **Disconnect** removes the selected local configuration and its backup. Revoke the grant in provider settings to invalidate it.

## Search and duplicate review

Use the ordinary search field to filter the visible folder immediately. For a deeper search, clear the current selection, open **Search Subfolders**, pick **All files** or **Duplicate candidates**, then choose **Scan**. The app requests a fresh [recursive metadata listing](https://rclone.org/commands/rclone_lsjson/) for that account and folder. It runs no background cloud index. Filter paths locally after the scan. **Stop** or close the sheet to cancel.

Each deep scan covers up to 12 levels. A listing exceeding 10,000 files or 8 MiB is rejected. Choose a narrower folder if necessary. The request times out after 90 seconds. The connector skips [Google Drive shortcuts](https://rclone.org/drive/#drive-skip-shortcuts) during recursive scans. Counts reflect only the entries returned by the provider. Unreadable folders, unsupported names, duplicate paths, aliases and depth limits can affect coverage.

Duplicate candidates require the same positive size, distinct remote IDs, and a matching SHA-256 or Dropbox content hash from the same provider. The app compares [provider metadata](https://rclone.org/overview/#hash) without downloading file contents. [OneDrive normally reports QuickXor](https://rclone.org/onedrive/#onedrive-hash-type), which cannot qualify a candidate. Files with no supported hash are skipped. A match needs human review. The app never automatically selects or removes candidates.

## Removal

Choose a search hit to browse its parent folder. Review the file there before selecting it. A missing ID makes a file read-only. Listings with ambiguous names cannot be used for removal. The review sheet includes the provider, local nickname and paths, including hidden selections. A fresh listing and individual metadata checks must still agree before each [remote deletion](https://rclone.org/commands/rclone_deletefile/).

Deleting a cloud file affects other devices and may affect collaborators. Local desktop exclusions do not apply. Google Drive requests Trash. Recovery depends on provider and account policy. A race remains possible after the last check. A batch can partially succeed. Refresh before retrying.

## Verification

The offline tests in [RemoteTests.swift](../tests/RemoteTests.swift) exercise separate account credentials, legacy discovery, path checks, cleanup of one mock account, strong-hash grouping, output limits and cancellation. Live OAuth, provider-specific permissions and recovery still need validation with disposable accounts on each service.
