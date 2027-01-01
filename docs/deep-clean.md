# App leftovers and deeper cleanup

Both inspections start on demand. Lightning McClean reads local names, identifiers and file metadata. It keeps results in memory during the review. No background job or cloud account is needed.

## App leftovers

In **Uninstaller**, open the leftovers view and select **Scan**. A result means that several Library locations share an identifier and no associated app was found during the check. An app on a disconnected disk, an unindexed location or another installation can still own the data.

The scanner checks the user’s Caches, Logs, Preferences, Saved Application State and Application Support directories. A candidate needs the same complete reverse-domain identifier in at least two locations, including a preferences plist or saved state. The scan compares those identifiers with the standard application folders, running apps, Spotlight’s application metadata and Launch Services. It also suppresses matches for known parent or child application identifiers.

Use the magnifying glass to inspect each location in Finder. Preferences, saved state and Application Support are for inspection only. If Spotlight supplies no application identifiers, the entire report is for inspection only.

## Deeper cleanup

In **System Junk**, open the deeper cleanup view, choose one source, then select **Scan**.

| Source | What is inspected | Available action |
| --- | --- | --- |
| App caches | Known cache directories under Application Support for Visual Studio Code, Cursor, Slack, Discord, Claude and Notion | Review one cache at a time after quitting the app |
| Mail downloads | Visible entries in the current and older Mail Downloads directories | Reveal in Finder |
| Trash | Visible entries in the signed-in user’s local Trash | Reveal in Finder |

Mail and Trash are separate opt-in inspections. macOS may restrict access. The scanner never opens mailbox databases, empties Trash or manages other volumes’ Trash folders.

## Before removal

Only cache and log candidates can be moved to Finder’s Trash here. Inspect the full path in **Review**. Cache folders can contain offline content. Shared identifiers can belong to multiple apps. Add an exclusion to lock a location. Lightning McClean rechecks the file snapshot, ownership and running apps before the move. For leftover candidates it also checks for installed apps again. Changes during the operation are still possible. Restore from Finder’s Trash if needed.

Each inspection considers up to 4,096 visible entries per source directory and measures up to 1,024 locations. Check the skipped count and any limit warning. Links, permissions, offline files and nested volumes can prevent full coverage. Sizes are logical byte totals. They do not predict reclaimed disk space.
