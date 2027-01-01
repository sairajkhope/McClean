# Storage growth alerts and cleanup rules

A growth rule prepares a review plan after a matching snapshot. You choose whether to investigate a folder and which files to remove. Rules work offline, without an account, an embedding model or another background service.

## Set up a rule

1. In **Storage Time Machine**, choose a folder and take a baseline snapshot.
2. Open **Growth Rules**. Choose a threshold from 100 MB to 25 GB and a trigger.
   - **The folder grows** compares the total logical size. Smaller increases can combine to reach the threshold. Deletions offset additions.
   - **A top-level item grows** tests each named entry separately. Optionally restrict matches to names containing specific text. The filter ignores case. A new item starts at zero when both snapshots contain complete name lists.
3. Choose **Space Explorer**, **Developer Cleanup**, **Large Files** or **Duplicates** as the review tool. Save the rule. It also evaluates the latest pair if one is already available.
4. Take another snapshot later, or opt into **Daily snapshot when idle on AC power** for one local folder. Configuring rules leaves the schedule unchanged. The daily job uses the [existing quiet-time checks](guide.md#storage-time-machine).
5. A matching comparison appears in Overview and Storage Time Machine. **Folders** lists all rules and pending alerts. **Review Plan** shows the 24 largest matching increases. Reveal an entry in Finder or click **Scan** on an accessible folder to start a fresh scan. Excluded items stay visible but their Scan action is unavailable.

For example, if a Projects folder contains a project that grew from 2 GB to 5 GB while another shrank by 4 GB, a 1 GB **per-item** rule finds the growing project. A 1 GB **folder** rule stays quiet.

## Limits and controls

- Use **Dismiss** to hide the current alert in Overview and **Undo Dismissal** to restore it. A new same-folder comparison replaces the previous alert. Save a disabled rule to pause it. To stop it altogether, choose **Remove Rule**.
- Comparisons use the two most recent same-folder snapshots in the history of 30 captures. Changing the From and To dates only changes the manual comparison. If either snapshot reports skips, new alerts wait for two consecutive complete captures.
- Each snapshot keeps up to 512 top-level names. If either snapshot groups remaining entries, per-item rules compare only entries named on both sides. Net folder growth can include grouped entries. A plan may have no individually identifiable cause.
- The plan uses names and logical sizes. Files may have changed since capture. The tool scans the selected folder again and the normal cleanup checks still apply. Rules never preselect, trash, evict or remotely delete anything.
- Up to 12 folders can have one rule each. The local file `~/Library/Application Support/McClean/storage.json.rules` holds the folder paths, filters, tool preferences and latest alert summaries. **Clear All History** clears recorded comparisons and pending alerts. Rules and schedules remain configured.
- Alerts appear in the app. No macOS notification permission is required. Scheduled capture signals an open app without transmitting paths or counts. Reopen Storage Time Machine or press **⌘R** there to reload saved snapshots.
