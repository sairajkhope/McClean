# Menu bar and Resource Detective

Enable **System Monitor → Show in menu bar** and click the lightning bolt. The menu samples while visible. Closing the popover clears its short history. A closed window can hand off to the smaller menu host when no desktop operation needs to stay open.

| Select | What you can inspect |
| --- | --- |
| Storage | Free space on the home volume. Open Space Explorer for a folder breakdown. |
| CPU or Memory | Trends for the Mac and up to four regular applications. Choose **Now** or **Peak** to rank apps. |
| Power | Battery, power source, thermal state and Bluetooth accessories that report a battery percentage through macOS HID services. Use the refresh button after reconnecting. |
| Network | Download and upload rates on active Wi-Fi and Ethernet interfaces, with an optional internet test. |
| Mac health | The number of resource checks currently below their thresholds. See the individual factors and missing readings. |
| External drives | Local external volumes reported by macOS under `/Volumes`. Check space, reveal a volume in Finder or confirm ejection. |
| Protection or App & CLI updates | The available monitor status or update report. Opening the menu does not initiate a scan, package check or update. |

## Resource Detective

Open **System Monitor → Resource Detective**. Choose a metric and compare current and peak readings for the top ten readable application processes. Samples stay in memory while the panel is active. It takes an initial pair of readings for rates, then samples approximately every two seconds. Each chart covers up to 30 readings and scales to that app’s own peak. Switching metrics, closing the sheet or leaving the app clears the history.

- **CPU** uses 100% for one fully occupied core, so multi-threaded apps can exceed 100%.
- **Memory** uses physical footprint. The whole-Mac memory estimate includes other system activity.
- **Wakeups** shows package idle wakeups per second. This can help explain energy use but cannot attribute watt-hours or battery drain to individual apps.
- **Network** reads local `nettop` summaries for external interfaces only while this tab is active. It adds received and sent bytes. It requests no individual connection addresses. Closed sockets, missing counters and process restarts can interrupt a series.

App rows cover main processes only. Browser renderers, helpers, background daemons and activity outside the visible sampling window can account for additional usage. No data is written to disk by the panel.

## Health checks

The score counts passing checks among available readings. For example, 3/3 means all three available checks passed. A fourth CPU check appears once five readings are available. Storage and memory flag at 90% usage. CPU flags when its last five readings average 85% or more. Thermal state flags at serious or critical. These thresholds highlight possible resource pressure. They cannot establish battery condition, hardware reliability or malware status.

## Network and devices

The menu’s passive traffic chart reads local counters only. **Test speed…** first explains data usage. Choosing **Run Internet Test** runs the macOS [networkQuality command](https://keith.github.io/xcode-man-pages/networkQuality.8.html) against its default service. It can transfer significant data. Use **Cancel**, go back or dismiss the menu to stop a running test. The app requests termination after 45 seconds. Test throughput uses megabits per second. Passive traffic uses bytes per second.

Accessory readings are best effort. Devices that do not expose the relevant properties, including many headphones, may be absent. No pairing or connection is attempted.

Close files on all volumes of an external disk before ejecting. **Eject… → Confirm Eject** rechecks the path, UUID, volume name and eligibility, then requests [normal macOS ejection](https://developer.apple.com/documentation/appkit/nsworkspace/unmountandejectdevice%28at%3A%29). This may disconnect sibling volumes. If identity is unavailable, the drive changes, or the system refuses, check Finder. There is no forced unmount.
