import SwiftUI

struct PowerReport: Sendable {
  struct Blocker: Identifiable, Sendable {
    var id: String
    var events = 0
    var longest = 0
  }
  var blockers = [String: Blocker]()
  var wakes = 0
  var first: Int?
  var last: Int?
  var sampledAC = false
  var firstTime = "", lastTime = ""
  var ranking: [Blocker] {
    blockers.values.sorted { ($0.longest, $0.events) > ($1.longest, $1.events) }
  }
  mutating func add(_ line: String) {
    if line.contains("PreventUserIdleSystemSleep") || line.contains("PreventSystemSleep") {
      guard let name = line.firstMatch(of: #/(?i)pid\s+\d+\(([^)]+)\)/#)?.1 else { return }
      let key = String(name.prefix(100))
      var value = blockers[key] ?? Blocker(id: key)
      value.events += 1
      let body =
        line.prefix(10).contains("-") && line.first?.isNumber == true
        ? line.dropFirst(19) : line[...]
      if let time = body.firstMatch(of: #/\s(\d+):(\d{2}):(\d{2})(?:\s|$)/#) {
        let hours = min(100_000, Int(time.1) ?? 0)
        let minutes = Int(time.2) ?? 0
        let secs = hours * 3600 + minutes * 60 + (Int(time.3) ?? 0)
        value.longest = max(value.longest, secs)
      }
      blockers[key] = value
    } else if line.contains("Wake from") || line.contains("Entering Sleep")
      || line.contains("FullWake from")
    {
      if line.contains("Wake from") { wakes += 1 }
      if let match = line.firstMatch(of: #/Charge:\s*(\d+)%/#), let level = Int(match.1) {
        let time = String(line.dropFirst(11).prefix(5))
        if first == nil {
          first = level
          firstTime = time
        }
        last = level
        lastTime = time
        if line.contains("Using AC") { sampledAC = true }
      }
    }
  }
  static func load(overnight: Bool, now: Date = Date()) throws -> Self {
    var result = Self()
    if !overnight {
      let data = try Tool.run("/usr/bin/pmset", ["-g", "assertions"])
      for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        result.add(String(line))
      }
      return result
    }
    let calendar = Calendar.current
    let midnight = calendar.startOfDay(for: now)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let start = formatter.string(from: calendar.date(byAdding: .hour, value: -4, to: midnight)!)
    let end = formatter.string(
      from: min(now, calendar.date(byAdding: .hour, value: 8, to: midnight)!))
    // Filter the potentially large log as it streams. Keep no raw assertion titles.
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    process.arguments = ["-g", "log"]
    process.qualityOfService = .utility
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    let fd = pipe.fileHandleForReading.fileDescriptor
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    var line = [UInt8]()
    let lower = Array(start.utf8)
    let upper = Array(end.utf8)
    while true {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count == 0 { break }
      if count < 0 {
        if errno == EINTR { continue }
        throw ToolError("Couldn’t read the power log.")
      }
      autoreleasepool {
        var offset = 0
        while offset < count {
          let next = buffer[offset..<count].firstIndex(of: 10) ?? count
          line.append(contentsOf: buffer[offset..<next].prefix(4096 - line.count))
          if next < count {
            if line.count >= 19, line.first == 50 {
              let stamp = line.prefix(19)
              if !stamp.lexicographicallyPrecedes(lower) && !upper.lexicographicallyPrecedes(stamp)
              {
                result.add(String(decoding: line, as: UTF8.self))
              }
            }
            line.removeAll(keepingCapacity: true)
          }
          offset = next + 1
        }
      }
      if Task.isCancelled { throw CancellationError() }
    }
    process.waitUntilExit()
    if process.terminationStatus != 0 { throw ToolError("Power history is unavailable.") }
    return result
  }
}

struct BatteryView: View {
  @State private var report = PowerReport()
  @State private var night: PowerReport?
  @State private var overnight = false
  @State private var loading = false
  @State private var error = ""
  @State private var reload = UUID()
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Battery Detective").heading()
        Spacer()
        Picker("Period", selection: $overnight) {
          Text("Right now").tag(false)
          Text("Last night").tag(true)
        }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
        Button("Refresh") {
          if overnight { night = nil }
          reload = UUID()
        }.buttonStyle(ActionStyle()).disabled(loading)
      }
      Text(
        overnight
          ? "Yesterday at 8 PM through 8 AM today, or now if earlier. Charge readings come from recorded sleep and wake events."
          : "These processes have asked macOS to stay awake. Review unexpected activity before quitting an app."
      ).foregroundStyle(Color.muted)
      if loading {
        WorkflowState(symbol: "bolt", title: "Reading power events…", detail: "", loading: true)
      } else if !error.isEmpty {
        WorkflowState(symbol: "bolt", title: "Power data unavailable", detail: error)
      } else {
        HStack(spacing: 18) {
          Image(systemName: overnight ? "moon.stars.fill" : "bolt.fill").font(.largeTitle)
            .foregroundStyle(Color.sea)
          VStack(alignment: .leading, spacing: 5) {
            if overnight {
              if let a = report.first, let b = report.last {
                Text("\(a)% → \(b)%  ·  \(report.firstTime) – \(report.lastTime)").sectionTitle()
              } else {
                Text("No charge readings").sectionTitle()
              }
              Text("\(report.wakes) wake events" + (report.sampledAC ? " · includes AC power" : ""))
            } else {
              Text(
                report.blockers.count == 1
                  ? "1 process with sleep requests"
                  : "\(report.blockers.count) processes with sleep requests"
              ).sectionTitle()
            }
          }
          Spacer()
          Button("Activity Monitor") {
            NSWorkspace.shared.open(
              URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
          }.buttonStyle(.bordered)
        }.padding(18).background(Color.selected, in: RoundedRectangle(cornerRadius: 14))
        Text(overnight ? "Longest reported sleep request by process" : "Current sleep requests")
          .sectionTitle()
        ScrollView {
          LazyVStack(spacing: 0) {
            if report.blockers.isEmpty {
              Text("No matching requests found").foregroundStyle(Color.muted).padding(32)
            }
            ForEach(report.ranking) { row in
              HStack {
                Image(systemName: "cpu").foregroundStyle(Color.muted)
                Text(row.id).fontWeight(.medium).lineLimit(1)
                Spacer()
                Text(row.events == 1 ? "1 record" : "\(row.events) records").foregroundStyle(
                  Color.muted)
                Text(
                  row.longest > 0
                    ? Duration.seconds(row.longest).formatted(.time(pattern: .hourMinuteSecond))
                    : "—"
                ).monospacedDigit().frame(width: 100, alignment: .trailing)
              }.padding(15)
              Divider()
            }
          }
        }.listSurface()
        Text(
          "Requests can overlap and recur in the log. They suggest possible causes of drain. Per-app energy use isn’t measured."
        ).foregroundStyle(Color.muted)
      }
    }.onChange(of: overnight) { _, _ in reload = UUID() }.task(id: reload) {
      let past = overnight
      loading = true
      error = ""
      if past, let night {
        report = night
        loading = false
        return
      }
      let job = Task.detached(priority: .utility) { try PowerReport.load(overnight: past) }
      do {
        let result = try await withTaskCancellationHandler(
          operation: { try await job.value }, onCancel: { job.cancel() })
        guard !Task.isCancelled else { return }
        report = result
        if past { night = result }
      } catch {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
      }
      loading = false
    }
  }
}
