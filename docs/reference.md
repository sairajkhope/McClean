# CleanMyMac workflow research

These notes describe the reference products. See the project README for the features implemented in McClean.

## CleanMyMac X

MacPaw documents these user actions for the X generation. Its [App Store edition](https://macpaw.com/support/cleanmymac-x/knowledgebase/missing-features) has different capabilities, including a different set of checks in Smart Scan.

| Task | Documented interaction |
| --- | --- |
| Start a scan | [Smart Scan](https://macpaw.com/support/cleanmymac-x/knowledgebase/start-smart-scan) summarizes cleanup, protection and maintenance results. Users can inspect the details and change the selection before running tasks. |
| Review generated files | [System Junk](https://macpaw.com/support/cleanmymac-x/knowledgebase/system-junk) groups caches, logs and developer artifacts for review. |
| Locate large files | [Large & Old Files](https://macpaw.com/support/cleanmymac-x/knowledgebase/large-and-old) starts at 50 MB and leaves files unselected. Users can reveal candidates in Finder and choose to move them to Trash. |
| Understand disk usage | [Space Lens](https://macpaw.com/support/cleanmymac-x/knowledgebase/space-lens) maps the selected location and lets users explore its largest folders. |
| Remove an app | [Uninstaller](https://macpaw.com/support/cleanmymac-x/knowledgebase/uninstaller) groups an application with related files and distinguishes removal from resetting preferences and other state. |

## Installed reference

Static inspection with REA identified CleanMyMac **5.7.7**. The English menu resources list Smart Care, Cleanup, Performance, Applications, Protection, My Clutter and Space Lens. These labels establish the newer product's navigation vocabulary only.

| Bundle resource | REA evidence ID |
| --- | --- |
| `Contents/Info.plist` | `ev_16b23bc014e5bcf87f378ee2bc7f1ee35e6f33cd63c529fed9e1b27896f29cc8` |
| `Contents/Resources/en.lproj/Localizable.strings` | `ev_76c537020a5f7c8c0223d63fa9a86a9e4093ebebb9a80750ac9407f9c3b626ed` |

The original workflow study used documentation and metadata. The [0.4 benchmark](benchmark.md) subsequently exercised Space Lens in both versions on a synthetic folder. The documentation and bundle metadata leave the underlying scan rules, app ownership heuristics, [Safety Database](https://macpaw.com/support/cleanmymac-x/knowledgebase/safety-database) contents and malware detection logic unknown. A matching category label alone cannot establish that two cleaners will select the same files.

## 0.2 coverage

[MacPaw’s Cloud Cleanup](https://macpaw.com/support/cleanmymac/knowledgebase/cloud-cleanup) covers iCloud Drive, Google Drive, OneDrive and Dropbox. McClean relies on Finder-visible files and has no direct connections to remote accounts. Apple documents [local iCloud eviction](https://developer.apple.com/documentation/foundation/filemanager/evictubiquitousitem(at:)) separately from deletion.

McClean uses the locally installed rule file and a Downloads directory watcher alongside [Apple’s system protection](https://support.apple.com/guide/security/sec469d47bd8/web). Results have not been compared against MacPaw’s detection engine. [Homebrew cask support](https://docs.brew.sh/Manpage) covers a subset of installed software. Neither malware detection equivalence nor complete application coverage has been established.

## 0.3 coverage

The [Sparkle CLI](https://sparkle-project.org/documentation/sparkle-cli/) supports compatible third-party apps that publish their feed details. The [rclone connector](https://rclone.org/commands/rclone_config_create/) adds authenticated access to the default drive for three providers. McClean’s background monitor uses macOS file changes and checks local signatures after writes. It cannot guarantee prevention before launch. The feature boundaries, privacy implications and checks are described in the [README](../README.md).
