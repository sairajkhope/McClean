import Darwin
import SwiftUI

// MenuBarExtra can keep its view alive across openings. Use the actual window's
// occlusion state, so a hidden menu doesn't keep a timer or collect samples.
struct MenuVisibility: NSViewRepresentable {
  let change: (Bool) -> Void

  final class Probe: NSView {
    var change: ((Bool) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      if let window {
        NotificationCenter.default.addObserver(
          self, selector: #selector(update), name: NSWindow.didChangeOcclusionStateNotification,
          object: window)
        NotificationCenter.default.addObserver(
          self, selector: #selector(hide), name: NSWindow.willCloseNotification,
          object: window)
      }
      update()
    }
    @objc private func hide() { publish(false) }
    @objc private func update() {
      publish(window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor)
    }
    override func viewDidHide() {
      super.viewDidHide()
      hide()
    }
    override func viewDidUnhide() {
      super.viewDidUnhide()
      update()
    }
    private func publish(_ visible: Bool) {
      DispatchQueue.main.async { [weak self] in self?.change?(visible) }
    }
  }
  func makeNSView(context: Context) -> Probe {
    let probe = Probe()
    probe.change = change
    return probe
  }
  func updateNSView(_ view: Probe, context: Context) { view.change = change }
}

enum MenuMetric: String, CaseIterable {
  case processor = "CPU"
  case memory = "Memory"
  case battery = "Power"
  case network = "Network"
  case health = "Mac health"
  case drives = "External drives"

  var icon: String {
    switch self {
    case .processor: "cpu"
    case .memory: "memorychip"
    case .battery: "bolt"
    case .network: "arrow.up.arrow.down"
    case .health: "heart.text.square"
    case .drives: "externaldrive"
    }
  }
}

struct MenuAppSample: Identifiable {
  let id: pid_t
  let name: String
  let start: UInt64
  let cpuTime: UInt64
  let footprint: UInt64
  var wakeups: UInt64 = 0

  func cpuFraction(since previous: Self, elapsedTicks: UInt64) -> Double? {
    guard elapsedTicks > 0, start == previous.start, id == previous.id, cpuTime >= previous.cpuTime
    else { return nil }
    // ri_user_time and ri_system_time are Mach ticks, including on Apple silicon.
    return Double(cpuTime - previous.cpuTime) / Double(elapsedTicks)
  }

  @MainActor static func read() -> [Self] {
    NSWorkspace.shared.runningApplications.compactMap { app in
      guard app.activationPolicy == .regular, !app.isTerminated,
        app.processIdentifier > 0, let name = app.localizedName
      else { return nil }
      var info = rusage_info_v0()
      let result = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
          proc_pid_rusage(app.processIdentifier, RUSAGE_INFO_V0, $0)
        }
      }
      guard result == 0 else { return nil }
      return Self(
        id: app.processIdentifier, name: name, start: info.ri_proc_start_abstime,
        cpuTime: info.ri_user_time + info.ri_system_time, footprint: info.ri_phys_footprint,
        wakeups: info.ri_pkg_idle_wkups)
    }
  }
}

enum ResourceMetric: String, CaseIterable {
  case processor = "CPU"
  case memory = "Memory"
  case wakeups = "Wakeups"
  case traffic = "Network"

  var hint: String {
    switch self {
    case .processor: "Main processes only. One busy core is 100%."
    case .memory: "Physical footprint of each app’s main process."
    case .wakeups:
      "Idle wakeups per second can help explain energy use. They don’t measure battery drain."
    case .traffic:
      "Upload plus download on external interfaces, using local process totals from nettop."
    }
  }

  func display(_ value: Double) -> String {
    switch self {
    case .processor: value.formatted(.percent.precision(.fractionLength(1)))
    case .memory: size(Int64(clamping: UInt64(exactly: value) ?? 0))
    case .wakeups: value.formatted(.number.precision(.fractionLength(1))) + "/s"
    case .traffic: MenuVitals.rate(UInt64(exactly: value.rounded()) ?? 0)
    }
  }
}

struct MenuAppTrend: Identifiable {
  var app: MenuAppSample
  var samples = [Double]()
  var id: pid_t { app.id }
  var peak: Double { samples.max() ?? 0 }
  var current: Double { samples.last ?? 0 }
}

struct MenuHistory {
  private(set) var apps: [pid_t: MenuAppTrend] = [:]
  private var ticks: UInt64?
  private var time: TimeInterval?
  private var traffic = [pid_t: UInt64]()

  mutating func add(
    _ readings: [MenuAppSample], metric: ResourceMetric, totals: [pid_t: UInt64] = [:],
    now: TimeInterval = ProcessInfo.processInfo.systemUptime, clock: UInt64 = mach_absolute_time()
  ) {
    let elapsed = now - (time ?? now)
    let tickCount = clock >= (ticks ?? clock) ? clock - (ticks ?? clock) : 0
    var next = [pid_t: MenuAppTrend]()
    for app in readings {
      var record = apps[app.id] ?? MenuAppTrend(app: app)
      let previous = record.app
      let same = previous.start == app.start && apps[app.id] != nil && elapsed > 0 && elapsed < 10
      let value: Double?
      switch metric {
      case .processor:
        value = same ? app.cpuFraction(since: previous, elapsedTicks: tickCount) : nil
      case .memory:
        value = Double(app.footprint)
      case .wakeups:
        value =
          same && app.wakeups >= previous.wakeups
          ? Double(app.wakeups - previous.wakeups) / elapsed : nil
      case .traffic:
        if same, let current = totals[app.id], let old = traffic[app.id], current >= old {
          value = Double(current - old) / elapsed
        } else {
          value = nil
        }
      }
      if !same || value == nil { record.samples = [] }
      if let value {
        if record.samples.count == 30 { record.samples.removeFirst() }
        record.samples.append(value)
      }
      record.app = app
      next[app.id] = record
    }
    traffic = totals
    time = now
    ticks = clock
    apps = next
  }

  // Only per-process summaries are requested. No addresses or individual connections.
  static func networkTotals() async -> [pid_t: UInt64]? {
    guard
      let output = try? Tool.run(
        "/usr/bin/nettop",
        ["-n", "-P", "-x", "-J", "bytes_in,bytes_out", "-L", "1", "-t", "external"],
        timeout: 3)
    else { return nil }
    return decodeTotals(String(decoding: output, as: UTF8.self))
  }

  static func decodeTotals(_ output: String) -> [pid_t: UInt64]? {
    let lines = output.split(whereSeparator: \.isNewline)
    guard let header = lines.first,
      header.hasPrefix("time,,bytes_in,bytes_out") || header.hasPrefix(",bytes_in,bytes_out")
    else { return nil }
    var counts = [pid_t: UInt64]()
    for line in lines.dropFirst() {
      let fields = line.split(separator: ",").suffix(3)
      guard fields.count == 3, let name = fields.first, let dot = name.lastIndex(of: "."),
        let pid = pid_t(name[name.index(after: dot)...]), pid > 0,
        let incoming = UInt64(fields[fields.startIndex + 1]), let outgoing = UInt64(fields.last!),
        incoming <= UInt64.max - outgoing
      else { continue }
      counts[pid] = incoming + outgoing
    }
    return counts
  }
}

struct MenuApps: View {
  let metric: ResourceMetric
  let visible: Bool
  var expanded = false
  @State private var ranked = [MenuAppTrend]()
  @State private var sampling = true
  @State private var unavailable = false
  @State private var byPeak = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(metric.rawValue + " by app").sectionTitle()
        Spacer()
        Picker("Rank", selection: $byPeak) {
          Text("Now").tag(false)
          Text("Peak").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
      }.padding(.bottom, 7)
      if ranked.isEmpty {
        Text(
          unavailable
            ? "Network counters unavailable."
            : sampling ? "Sampling running apps…" : "No readable app data."
        )
        .foregroundStyle(Color.muted).padding(.vertical, 16)
      } else {
        let sorted = ranked.sorted { a, b in
          let l = byPeak ? a.peak : a.current
          let r = byPeak ? b.peak : b.current
          return l == r ? a.id < b.id : l > r
        }
        ForEach(sorted.prefix(expanded ? 10 : 4)) { item in
          HStack {
            Text(item.app.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            MenuChart(points: item.samples, maxValue: max(item.peak, 0.01))
              .frame(width: expanded ? 150 : 65, height: 20)
            Text(metric.display(byPeak ? item.peak : item.current))
              .monospacedDigit().foregroundStyle(Color.sea)
              .lineLimit(1).minimumScaleFactor(0.8).frame(width: 88, alignment: .trailing)
          }.frame(height: expanded ? 30 : 26)
            .help("Now " + metric.display(item.current) + " · Peak " + metric.display(item.peak))
        }
      }
      Divider().padding(.vertical, 8)
      Text(metric.hint)
        .font(.system(size: 11.5)).foregroundStyle(Color.muted)
        .fixedSize(horizontal: false, vertical: true)
    }.padding(15).panel().task(id: visible) {
      ranked = []
      guard visible else { return }
      sampling = true
      unavailable = false
      var history = MenuHistory()
      while !Task.isCancelled {
        let readings = MenuAppSample.read()
        let totals: [pid_t: UInt64]?
        if metric == .traffic { totals = await MenuHistory.networkTotals() } else { totals = [:] }
        guard !Task.isCancelled else { return }
        guard let totals else {
          ranked = []
          unavailable = true
          return
        }
        history.add(readings, metric: metric, totals: totals)
        ranked = history.apps.values.filter { !$0.samples.isEmpty }
        let quick = sampling && metric != .memory
        if !quick { sampling = false }
        do { try await Task.sleep(for: quick ? .milliseconds(600) : .seconds(2)) } catch { return }
        sampling = false
      }
    }
  }
}

struct MenuResourcePanel: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var phase
  @State private var visible = false
  @State private var metric = ResourceMetric.processor

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Resource Detective").sectionTitle()
        Spacer()
        Button("Done") { dismiss() }.buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
      }
      Text(
        "Top 10 app processes. Charts show the last 30 readings, each scaled to its own peak. Switching metrics clears the samples."
      )
      .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      Picker("Resource", selection: $metric) {
        ForEach(ResourceMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }.labelsHidden().pickerStyle(.segmented)
      ScrollView {
        if phase == .active {
          MenuApps(metric: metric, visible: visible, expanded: true).id(metric).padding(1)
        } else {
          Text("Sampling paused").foregroundStyle(Color.muted).padding()
        }
      }
    }.frame(width: 510, height: 550).padding(22).sheetSurface()
      .background(MenuVisibility { visible = $0 }).onExitCommand { dismiss() }
  }
}

// Static vector charts. No animation clock, no persisted history and no
// synthetic activity before enough samples have arrived.
struct MenuChart: View {
  let points: [Double]
  var maxValue: Double = 1
  var body: some View {
    Canvas { context, size in
      guard size.width > 3, size.height > 6 else { return }
      let height = size.height - 6
      let width = size.width - 3
      let spacing = width / 29
      let baseline = height + 3
      var guide = Path()
      guide.move(to: CGPoint(x: 0, y: baseline))
      guide.addLine(to: CGPoint(x: width, y: baseline))
      context.stroke(guide, with: .color(.divider), lineWidth: 1)
      var path = Path()
      let visible = points.suffix(30)
      var end = CGPoint.zero
      for (index, value) in visible.enumerated() {
        let x = CGFloat(index + 30 - visible.count) * spacing
        let fraction = min(1, max(0, value / max(maxValue, 0.01)))
        end = CGPoint(x: x, y: baseline - height * CGFloat(fraction))
        if index == 0 { path.move(to: end) } else { path.addLine(to: end) }
      }
      guard !visible.isEmpty else { return }
      var fill = path
      fill.addLine(to: CGPoint(x: width, y: baseline))
      fill.addLine(to: CGPoint(x: CGFloat(30 - visible.count) * spacing, y: baseline))
      fill.closeSubpath()
      context.fill(fill, with: .color(.selected))
      context.stroke(path, with: .color(.sea), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
      context.fill(
        Path(ellipseIn: CGRect(x: end.x - 2.5, y: end.y - 2.5, width: 5, height: 5)),
        with: .color(.sea))
    }.accessibilityHidden(true)
  }
}
