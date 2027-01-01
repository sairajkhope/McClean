import SwiftUI

struct MenuVitals {
  var disk: Reading?
  var memory: Reading?
  var processor: Reading?
  var loads = [Double]()
  var memoryLoads = [Double]()
  var battery: MenuBattery?
  var traffic = [MenuTraffic]()
  var sampling = true
  var dailyCount: Int?

  static func lastDailyCount() -> Int? {
    // A report can include a long package list and installer output.
    guard let file = try? FileHandle(forReadingFrom: DailyJob.record) else { return nil }
    defer { try? file.close() }
    guard let header = try? file.read(upToCount: 4096) else { return nil }
    return dailyUpdates(in: String(decoding: header, as: UTF8.self))
  }

  static func dailyUpdates(in report: String) -> Int? {
    for line in report.split(separator: "\n") {
      let fields = line.split(separator: " ", maxSplits: 1)
      if fields.count == 2, let count = Int(fields[0]), count >= 0,
        fields[1].hasPrefix("available before updates")
      {
        return count
      }
    }
    return nil
  }

  @MainActor mutating func collect(_ stats: Stats, _ rate: MenuTraffic?) {
    disk = stats.readings.first { $0.id == "Storage" }
    processor = stats.readings.first { $0.id == "CPU" }
    memory = stats.readings.first { $0.id == "Memory" }
    loads = stats.samples
    if let memory {
      if memoryLoads.count >= 30 { memoryLoads.removeFirst() }
      memoryLoads.append(memory.fraction)
    }
    if let rate {
      if traffic.count >= 30 { traffic.removeFirst() }
      traffic.append(rate)
    } else {
      traffic.removeAll()
    }
  }

  var powerSource: String {
    guard let battery else { return "No battery data" }
    if battery.charging { return "Charging" }
    return battery.external ? "Plugged in" : "On battery"
  }

  static func rate(_ bytes: UInt64) -> String {
    if bytes < 1000 { return "\(bytes) B/s" }
    let places = min(4, Int(log10(Double(bytes)) / 3))
    let number = Double(bytes) / pow(1000, Double(places))
    let unit = ["B", "KB", "MB", "GB", "TB"][places]
    return number.formatted(.number.precision(.fractionLength(0...1))) + " \(unit)/s"
  }
}

struct Companion: View {
  @ObservedObject var model: Model
  @ObservedObject var monitor: GuardModel
  @ObservedObject var updates: UpdateModel
  var launch: ((MenuDestination) -> Void)? = nil
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismiss) private var dismiss
  @State private var visible = false
  @State var vitals = MenuVitals()
  @State var detail: MenuMetric?

  private func openApp() {
    if let launch {
      launch(MenuDestination(model.page))
    } else {
      dismiss()
      openWindow(id: "main")
      NSApp.activate(ignoringOtherApps: true)
    }
  }

  private var canNavigate: Bool {
    MenuSession.shared.operations == 0 && !model.working && !model.confirm && !model.showAbout
      && !model.showExclusions
      && !model.showTools && !monitor.show && !monitor.confirm
      && !updates.showSchedule && !updates.confirmInstall && updates.report.isEmpty
  }
  private func go(_ page: Page, _ route: MenuDestination.Detail = .page) {
    if let launch {
      launch(MenuDestination(page, route))
      return
    }
    if canNavigate {
      model.go(page)
      if page == .smart && !model.scanning && model.smart.reports.isEmpty { model.scan() }
      if route == .matches { monitor.show = true }
      if route == .daily { updates.action("Daily report") }
    }
    openApp()
  }

  private var scanLabel: String {
    if model.page == .smart {
      if model.scanning { return "View Smart Scan" }
      if !model.smart.reports.isEmpty { return "Review Smart Scan" }
    }
    return "Start Smart Scan"
  }

  var body: some View {
    VStack(spacing: 12) {
      HStack {
        if let detail {
          Button {
            self.detail = nil
          } label: {
            HStack(spacing: 7) {
              Image(systemName: "chevron.left").fontWeight(.semibold)
              Text(detail.rawValue).sectionTitle()
            }.padding(.horizontal, 8).frame(height: 38).contentShape(Rectangle())
          }.accessibilityLabel("Back to overview").accessibilityValue(detail.rawValue)
        } else {
          Wordmark()
        }
        Spacer()
        Button(action: openApp) {
          HStack(spacing: 5) {
            Text("Open app")
            Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
          }.fontWeight(.medium).foregroundStyle(Color.sea)
            .padding(.horizontal, 9).frame(height: 32).contentShape(Rectangle())
        }.accessibilityLabel("Open \(Brand.name)")
      }
      ScrollView(.vertical) {
        if let detail {
          MenuDetail(metric: detail, vitals: vitals, visible: visible, go: { go($0) })
        } else {
          overview
        }
      }.id(detail).scrollBounceBehavior(.basedOnSize).frame(maxHeight: .infinity)
      HStack(spacing: 12) {
        if canNavigate {
          Button {
            go(.smart)
          } label: {
            Label(scanLabel, systemImage: Page.smart.symbol).frame(maxWidth: .infinity)
          }.buttonStyle(ActionStyle())
        } else {
          Button(action: openApp) {
            Text("Return to app").frame(maxWidth: .infinity)
          }.buttonStyle(ActionStyle())
        }
        Button {
          NSApp.terminate(nil)
        } label: {
          Text("Quit").fontWeight(.medium).padding(.horizontal, 12)
            .frame(height: 36).contentShape(Rectangle())
        }.keyboardShortcut("q").accessibilityLabel("Quit \(Brand.name)")
      }
    }
    .padding(16)
    .frame(width: 404, height: min(582, (NSScreen.main?.visibleFrame.height ?? 640) - 32))
    .background(Color.paper).foregroundStyle(Color.ink).buttonStyle(TileStyle())
    .preferredColorScheme(.light).tint(.sea)
    .background(MenuVisibility { visible = $0 })
    .task(id: visible) { if visible { await sample() } }
    .onChange(of: visible) { _, shown in
      if !shown {
        detail = nil
        vitals = MenuVitals()
      }
    }
  }

  @MainActor private func sample() async {
    let stats = Stats()
    var network = MenuNetwork()
    var counter = 0
    while !Task.isCancelled {
      if counter > 0 { stats.refresh() }
      var next = vitals
      next.collect(stats, network.sample())
      next.sampling = counter == 0
      if counter % 6 == 0 {
        monitor.refresh()
        next.battery = MenuBattery.read()
        next.dailyCount = MenuVitals.lastDailyCount()
      }
      vitals = next
      do { try await Task.sleep(for: counter == 0 ? .milliseconds(500) : .seconds(2)) } catch {
        return
      }
      counter += 1
    }
  }

  private var overview: some View {
    VStack(spacing: 11) {
      Button {
        go(.space)
      } label: {
        MenuStorage(disk: vitals.disk)
      }.help("Open Space Explorer")
      VStack(spacing: 0) {
        metricRow(.processor, .memory)
        Divider().padding(.horizontal, 12)
        metricRow(.battery, .network)
        Divider().padding(.horizontal, 12)
        HStack(spacing: 0) {
          extra(.health, note: MenuHealth(vitals).score)
          Divider().padding(.vertical, 6)
          extra(.drives)
        }.frame(height: 38)
      }.padding(3).panel()
      VStack(spacing: 0) {
        status(
          .malware, title: "Protection", note: protectionStatus,
          warning: !monitor.findings.isEmpty,
          route: monitor.findings.isEmpty ? .page : .matches)
        Divider().padding(.horizontal, 12)
        status(
          .updates, title: "App & CLI updates", note: updateStatus,
          route: vitals.dailyCount != nil && !updates.busy && !updates.checked ? .daily : .page)
      }.padding(3).panel()
      HStack(spacing: 2) {
        shortcut(.developer, "Developer")
        shortcut(.history, "History")
        shortcut(.privacy, "Privacy")
      }
    }.padding(1)
  }

  private func extra(_ metric: MenuMetric, note: String? = nil) -> some View {
    Button {
      detail = metric
    } label: {
      HStack(spacing: 6) {
        Image(systemName: metric.icon).foregroundStyle(Color.sea)
        Text(metric.rawValue)
        Spacer(minLength: 0)
        if let note { Text(note).monospacedDigit().foregroundStyle(Color.sea) }
        MenuChevron()
      }.padding(.horizontal, 12).frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle()).font(.system(size: 13, weight: .medium))
        .lineLimit(1).minimumScaleFactor(0.85)
    }
  }

  private var protectionStatus: String {
    let n = monitor.findings.count
    if n > 0 { return n == 1 ? "1 match" : "\(n) matches" }
    if monitor.changing { return "Updating…" }
    if !monitor.enabled { return "Monitor off" }
    if monitor.message.hasPrefix("No recent heartbeat") { return "Check monitor" }
    if monitor.message.hasPrefix("Waiting") { return "Waiting for monitor" }
    return "Monitor on"
  }

  private var updateStatus: String {
    if updates.busy { return updates.checking ? "Checking…" : "Working…" }
    if updates.checked { return "\(updates.apps.count) available" }
    if let n = vitals.dailyCount { return "\(n) at last check" }
    return updates.scheduled ? "Daily check on" : "Check for updates"
  }

  private func metricRow(_ first: MenuMetric, _ second: MenuMetric) -> some View {
    HStack(spacing: 0) {
      metric(first)
      Divider().padding(.vertical, 10)
      metric(second)
    }.frame(height: 80)
  }

  private func metric(_ metric: MenuMetric) -> some View {
    Button {
      detail = metric
    } label: {
      MenuTile(metric: metric, vitals: vitals)
    }.help("Show \(metric.rawValue) details")
  }

  private func status(
    _ page: Page, title: String, note: String,
    warning: Bool = false, route: MenuDestination.Detail
  ) -> some View {
    Button {
      go(page, route)
    } label: {
      HStack(spacing: 8) {
        Image(systemName: page.symbol).foregroundStyle(Color.sea).frame(width: 18)
        Text(title).fontWeight(.medium)
        Spacer(minLength: 2)
        Text(note).font(.system(size: 12)).monospacedDigit()
          .foregroundStyle(warning ? Color.caution : Color.muted)
        MenuChevron()
      }.lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 11).frame(height: 35).contentShape(Rectangle())
    }.help(route == .daily ? "Review the daily report" : "Open \(page.rawValue)")
  }

  private func shortcut(_ page: Page, _ title: String) -> some View {
    Button {
      go(page)
    } label: {
      HStack(spacing: 6) {
        Image(systemName: page.symbol).foregroundStyle(Color.sea)
        Text(title)
      }.font(.system(size: 12.5, weight: .medium))
        .frame(maxWidth: .infinity).frame(height: 30).contentShape(Rectangle())
    }.accessibilityLabel(page.rawValue).help(page.rawValue)
  }
}
