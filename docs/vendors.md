# Publisher releases

Open **App & CLI Updates → Publisher releases** for apps with their own update channels. The sheet first reads local app metadata, without making a network request.

1. Select the apps you want to check. Nothing is selected initially. The site beside each app is the service that will receive a request.
2. Click **Check selected**. A check for a publisher covers both installed copies if one is in `/Applications` and the other in `~/Applications`.
3. Review the installed bundle version and comparison. **Publisher** opens a fixed release or support page in your browser. Use the app’s own updater or the package manager that installed it. Use **App Store updates** for apps from the Mac App Store.

These comparisons are advisory. They cannot trigger installation, add downloads to the review queue or change your daily update settings. The release sheet discards its results when closed. Reopen it after installing an update.

## Supported feeds

| Standard app name | Release metadata | Manual review |
| --- | --- | --- |
| Firefox | [Mozilla product details](https://product-details.mozilla.org/1.0/firefox_versions.json) | [Firefox releases](https://www.mozilla.org/firefox/releases/) |
| Google Chrome | [Chromium Dash for stable macOS](https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Mac&num=1) | [Update Chrome](https://www.google.com/chrome/update/) |
| KeePassXC | [GitHub release metadata](https://api.github.com/repos/keepassxreboot/keepassxc/releases/latest) | [KeePassXC releases](https://github.com/keepassxreboot/keepassxc/releases/latest) |
| Obsidian | [GitHub release metadata](https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest) | [Obsidian releases](https://github.com/obsidianmd/obsidian-releases/releases/latest) |
| Signal | [GitHub release metadata](https://api.github.com/repos/signalapp/Signal-Desktop/releases/latest) | [Signal Desktop releases](https://github.com/signalapp/Signal-Desktop/releases/latest) |
| Visual Studio Code | [Microsoft stable releases](https://update.code.visualstudio.com/api/releases/stable) | [Visual Studio Code updates](https://code.visualstudio.com/updates) |

Lightning McClean checks these exact app names and bundle identifiers in the two Applications folders. It skips linked metadata, missing or unfamiliar versions and apps with App Store receipts. A name and identifier match cannot establish authenticity. You may see the same app in Homebrew or signed Sparkle results.

The comparison uses numeric versions with two to four components. A local bundle can be behind an in-app patch or on a different channel, such as Firefox ESR. A newer public release may have different system requirements or a staged rollout. A failed check means the release could not be confirmed. You can try again or visit the publisher directly.

## Privacy and resource limits

Checks use fixed HTTPS requests without accounts, API tokens or persistent cookies. The request identifies the product, and the service can see your network address. Local paths, installed versions and other inventory remain on the Mac. Clicking a publisher link opens a separate browser session with its own privacy settings.

At most six feeds run sequentially, with one request per selected product. Each request has a 12-second resource timeout and a 256 KiB response limit. Redirects are declined. [GitHub’s latest release API](https://docs.github.com/en/rest/releases/releases#get-the-latest-release) is used for the three GitHub sources. Drafts and prereleases are excluded. **Cancel check** stops pending work. An unavailable feed leaves the other results usable.
