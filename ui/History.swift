import AppKit

enum QuietTime {
  static func building(_ output: String) -> Bool {
    let tools: Set<String> = [
      "cargo", "rustc", "rustdoc", "swiftc", "swift-frontend", "swift-build", "clang", "clang++",
      "cc1", "c++", "gcc", "g++", "ld", "link", "xcodebuild", "XCBBuildService", "make", "cmake",
      "ninja", "gradle", "go", "esbuild", "webpack", "vite", "tsc", "bazel", "mvn", "javac",
    ]
    return output.split(separator: "\n").contains { line in
      let command = String(line).trimmingCharacters(in: .whitespaces)
      return tools.contains((command as NSString).lastPathComponent)
        || command.hasPrefix("npm run build")
    }
  }
  static var reason: String? {
    let idle = CGEventSource.secondsSinceLastEventType(
      .combinedSessionState, eventType: CGEventType(rawValue: UInt32.max)!)
    guard idle.isFinite, idle >= 300 else { return "Waiting for five minutes of inactivity." }
    guard let data = try? Tool.run("/usr/bin/pmset", ["-g", "batt"]),
      String(decoding: data, as: UTF8.self).contains("'AC Power'"),
      !ProcessInfo.processInfo.isLowPowerModeEnabled
    else { return "Waiting for AC power with Low Power Mode off." }
    guard let processes = try? Tool.run("/bin/ps", ["-axo", "comm="]), !processes.isEmpty,
      !building(String(decoding: processes, as: UTF8.self))
    else { return "Waiting for builds to finish." }
    return nil
  }
}

struct StorageSnapshot: Codable, Identifiable, Sendable {
  struct Summary: Codable, Sendable {
    let entries: [String: Int64]
    let other: Int64
    let omitted, skipped, visited: Int
    var total: Int64 { entries.values.reduce(other, +) }
  }
  let id: UUID
  let date: Date
  let root: String
  let free: Int64?
  let summary: Summary
  struct Delta: Identifiable {
    let name: String
    let before, after: Int64?
    let aggregate: Bool
    var id: String { aggregate ? "" : name }
    var change: Int64 { (after ?? 0) - (before ?? 0) }
  }
  func changes(from old: Self) -> [Delta] {
    guard old.root == root else { return [] }
    let names: Set<String>
    var rows = [Delta]()
    if old.summary.omitted + summary.omitted > 0 {
      // Only compare named entries represented on both sides of the cutoff.
      names = Set(summary.entries.keys).intersection(old.summary.entries.keys)
      let before = old.summary.total - names.reduce(0) { $0 + (old.summary.entries[$1] ?? 0) }
      let after = summary.total - names.reduce(0) { $0 + (summary.entries[$1] ?? 0) }
      rows.append(Delta(name: "Other entries", before: before, after: after, aggregate: true))
    } else {
      names = Set(summary.entries.keys).union(old.summary.entries.keys)
    }
    rows += names.map {
      Delta(name: $0, before: old.summary.entries[$0], after: summary.entries[$0], aggregate: false)
    }
    return rows.filter { $0.change != 0 || $0.before == nil || $0.after == nil }.sorted {
      abs($0.change) > abs($1.change)
    }
  }
}

enum History {
  static let label = "org.mcclean.storage"
  static let file = Background.support.appendingPathComponent("storage.json")
  static let status = Background.support.appendingPathComponent("storage-status.txt")
  static var tracked: String? {
    guard let plist = NSDictionary(contentsOf: Background.file(label)),
      let args = plist["ProgramArguments"] as? [String], args.count == 3, args[1] == "--snapshot"
    else { return nil }
    return args[2]
  }
  static func track(_ root: String?) throws {
    if let root {
      guard
        try URL(fileURLWithPath: root).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
          == true
      else { throw ToolError("Choose a folder on a local volume.") }
    }
    if Background.enabled(label) {
      try Background.configure(label, "daily-updates", enable: false, settings: [:])
      _ = unlink(status.path)
    }
    if let root {
      try Background.configure(
        label, "daily-updates", enable: true, settings: ["StartCalendarInterval": ["Minute": 30]],
        arguments: ["--snapshot", root])
    }
  }
  static func load(_ url: URL = file) throws -> [StorageSnapshot] {
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    try Background.secure(url)
    return try JSONDecoder().decode([StorageSnapshot].self, from: Data(contentsOf: url))
  }
  static func capture(_ root: String) throws -> StorageSnapshot {
    let exe = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent(
      "scanner")
    let (code, data) = try Tool.command(exe.path, ["snapshot", root], timeout: 120)
    guard code == 0 else {
      throw ToolError(
        "Folder unavailable or scan exceeded two minutes. Try a smaller local folder.")
    }
    let summary = try JSONDecoder().decode(StorageSnapshot.Summary.self, from: data)
    let attrs = try? FileManager.default.attributesOfFileSystem(forPath: root)
    return StorageSnapshot(
      id: UUID(), date: Date(), root: root, free: attrs?[.systemFreeSize] as? Int64,
      summary: summary)
  }
  @discardableResult static func save(_ snapshot: StorageSnapshot?, at url: URL = file) throws
    -> [StorageSnapshot]
  {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    if url == file { try Background.prepare() }
    let fd = open(url.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw ToolError("History lock unavailable.") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw ToolError("History in use.") }
    var all = [StorageSnapshot]()
    if let snapshot { all = Array((try load(url) + [snapshot]).suffix(30)) }
    let data = try JSONEncoder().encode(all)
    if url == file {
      try Background.store(data, at: url)
    } else {
      try data.write(to: url, options: .atomic)
    }
    return all
  }
  static func scheduled(_ root: String) {
    guard tracked == root else { return }
    let today = stamp(root)
    if let previous = try? String(contentsOf: status, encoding: .utf8),
      previous.hasPrefix(today + "\n")
    {
      return
    }
    guard QuietTime.reason == nil else { return }
    do {
      if try load().contains(where: { $0.root == root && Calendar.current.isDateInToday($0.date) })
      {
        try Background.store(Data((today + "\nCaptured today").utf8), at: status)
        return
      }
      try Background.store(Data((today + "\nDaily snapshot started").utf8), at: status)
      guard
        try URL(fileURLWithPath: root).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
          == true
      else { throw ToolError("Local volume unavailable.") }
      let snapshot = try capture(root)
      if tracked == root {
        try save(snapshot)
        try Background.store(Data((today + "\nCaptured today").utf8), at: status)
      }
    } catch {
      if tracked == root {
        try? Background.store(
          Data((today + "\nSnapshot failed. Check folder access or choose a smaller folder.").utf8),
          at: status)
      }
    }
  }
  static func dailyStatus(_ root: String) -> String {
    let prefix = stamp(root) + "\n"
    guard let text = try? String(contentsOf: status, encoding: .utf8), text.hasPrefix(prefix) else {
      return "Checks hourly while signed in. Keep McClean in its current location."
    }
    return String(text.dropFirst(prefix.count))
  }
  static func stamp(_ root: String) -> String {
    Calendar.current.startOfDay(for: Date()).description + "|" + root
  }
}
