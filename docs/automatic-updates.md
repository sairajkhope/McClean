# Daily checks and automatic updates

Open **App & CLI Updates → Schedule**. Daily checks and every install source start off. For a report only, enable the daily check and leave Homebrew refresh and all automatic install boxes unchecked. Each source has its own switch. Older policies do not opt you into npm updates.

Use the pause icon beside an update to exclude it from scheduled installs. Use **Schedule → Paused items** to resume individual items even when they are missing from the current results. Pausing does not stop a package manager already running or prevent it from changing dependencies. Manual updates still require review.

## How the daily job runs

A per-user LaunchAgent launches a short-lived helper while you are signed in. Keep Lightning McClean at the same path. After moving it, open Schedule and save again to register the new path. There is no continuously running update service.

By default, the first eligible check starts on the hour from noon through 11 p.m. local time. It waits for five idle minutes, AC power, Low Power Mode off and no recognized build processes. Build detection is heuristic. An ineligible start retries hourly. Once a report or checkpoint exists for today, the helper exits on later starts. An interrupted installation never triggers an immediate automatic retry.

The helper checks policy again before invoking each installer. It stops when the schedule is disabled or quiet conditions change. Package managers run serially without terminal input. McClean locks update operations across its desktop app and scheduled helper. Outside installers and your own Terminal commands do not take this lock.

| Source | What can run unattended |
| --- | --- |
| Homebrew apps | Official, unpinned, checksum-pinned app-only casks with eligible signed bundles. Casks with package installers or complex actions need review. |
| Homebrew formulae | Unpinned formulae from Homebrew core. Homebrew can update dependencies, including tools in active use. |
| Global npm | Stable, exact patch upgrades from the public npm registry. For example, 1.2.3 to 1.2.5 qualifies. Major and minor changes require review. |
| Standalone apps | Closed, signed applications with an HTTPS Sparkle feed and a public Ed25519 key. McClean excludes App Store receipts and recognized Homebrew apps. The noninteractive Sparkle driver skips updates requiring authorization or a package installer. |

Homebrew refresh runs only when separately enabled. A failed refresh defers Homebrew upgrades. Homebrew offers and install receipts are rechecked. McClean disables Homebrew’s automatic follow-up upgrades of reverse dependents. After library updates, other tools may need a separate repair or upgrade. McClean relies on Homebrew and publisher update systems for the actual installation. [Publisher comparisons](vendors.md) and App Store handoffs remain manual.

Global npm checks look for npm in the standard Homebrew or local bin directories. Automatic installation requires an ordinary, unlinked package with a matching installed version. McClean checks the public tarball URL and SHA-512 metadata of the target. For an installed package lacking a resolved URL, the installed and published manifests must agree on the HTTPS source repository. Matching metadata alone cannot prove publisher identity. Private, deprecated and explicitly linked packages, custom registries, Node.js, npm and Corepack are excluded. A target declaring install hooks needs review. McClean disables npm lifecycle scripts for both manual and unattended installation. Some tools depend on these scripts for setup.

## Reports and recovery

Open **Tools → Daily report** for the latest local report. Each attempted automatic update gets a checkpoint before the installer and a result afterward. If interrupted, check the installed version before retrying. If storage cannot be updated, the job stops. Interrupted operations may have changed files. App names, versions and results are kept locally in `~/Library/Application Support/McClean/last-update.txt`. Update checks contact the corresponding registries and publishers.

**Restore** lists up to five recent signed app backups. Eligible updates require a successful clone and signature checks before replacement. The updated bundle must retain the same signer team and identifier. Restoring an app does not revert data, Homebrew receipts or dependencies. CLI packages have no McClean rollback. Pause an affected update before restoring and review any version mismatch manually.

## Offline verification

`tests/AutomaticTests.swift` simulates package inventories, policy changes, revoked approval, stale offers, failed checkpoints and preview routing. These checks do not install software, configure a live LaunchAgent or contact registries.
