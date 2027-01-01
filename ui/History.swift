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
      abs($0.change) == abs($1.change) ? $0.name < $1.name : abs($0.change) > abs($1.change)
    }
  }
}

enum History {
  static let label = "org.mcclean.storage"
  static let file = Background.support.appendingPathComponent("storage.json")
  static let status = Background.support.appendingPathComponent("storage-status.txt")
  static let captured = Notification.Name("org.mcclean.storage.didCapture")

  struct AlertSaveFailure: LocalizedError {
    let snapshots: [StorageSnapshot]
    var errorDescription: String? {
      "History saved. Growth alerts couldn’t be updated. Check the local rules file."
    }
  }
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
  fileprivate static func withLock<T>(_ url: URL, _ action: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    if url == file { try Background.prepare() }
    let fd = open(url.path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
    guard fd >= 0 else { throw ToolError("History lock unavailable.") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw ToolError("History in use.") }
    return try action()
  }
  @discardableResult static func save(_ snapshot: StorageSnapshot?, at url: URL = file) throws
    -> [StorageSnapshot]
  {
    try withLock(url) {
      var all = [StorageSnapshot]()
      if let snapshot { all = Array((try load(url) + [snapshot]).suffix(30)) }
      let data = try JSONEncoder().encode(all)
      if url == file {
        try Background.store(data, at: url)
      } else {
        try data.write(to: url, options: .atomic)
      }
      do {
        try GrowthRules(history: url).refresh(all)
      } catch {
        throw AlertSaveFailure(snapshots: all)
      }
      return all
    }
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
        let note: String
        do {
          try save(snapshot)
          note = "Captured today"
        } catch is AlertSaveFailure {
          note = "Captured today. Check growth rules in Storage Time Machine."
        }
        try Background.store(Data((today + "\n" + note).utf8), at: status)
        // Wake open screens only. No names, paths, byte counts or actions cross processes.
        DistributedNotificationCenter.default().post(name: captured, object: nil)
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
      return "Checks hourly while signed in. Keep Lightning McClean in its current location."
    }
    return String(text.dropFirst(prefix.count))
  }
  static func stamp(_ root: String) -> String {
    Calendar.current.startOfDay(for: Date()).description + "|" + root
  }
}

// Automatic review is a small projection of the same two snapshots shown in the
// app. Persist only their IDs and a net change, never a second copy of the paths.
struct GrowthRule: Codable, Equatable, Sendable, Identifiable {
  enum Review: String, CaseIterable, Codable, Sendable {
    case space = "Space Explorer"
    case developer = "Developer Cleanup"
    case large = "Large Files"
    case duplicates = "Duplicates"
  }
  struct Event: Codable, Equatable, Sendable {
    let before, after: UUID
    let date: Date
    let change: Int64
    var dismissed = false
  }
  static let limits: [Int64] = [100, 500, 1_000, 2_000, 5_000, 10_000, 25_000]
  let root: String
  var id: String { root }
  var enabled = true
  var thresholdMB: Int64 = 1_000
  var individual = false
  var contains = ""
  var review = Review.space
  var event: Event?
  var threshold: Int64 { thresholdMB * 1_000_000 }

  var valid: Bool {
    root.hasPrefix("/") && !root.utf8.contains(0) && root.utf8.count <= 1024
      && URL(fileURLWithPath: root, isDirectory: true).standardized.path == root
      && Self.limits.contains(thresholdMB) && contains.utf8.count <= 256
  }

  static func safeName(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(47)
      && !name.utf8.contains(0)
  }

  func candidates(from before: StorageSnapshot, to after: StorageSnapshot) -> [StorageSnapshot
    .Delta]
  {
    guard enabled, valid, before.root == root, after.root == root, before.id != after.id,
      before.summary.skipped == 0, after.summary.skipped == 0, before.date <= after.date
    else { return [] }
    if !individual && after.summary.total - before.summary.total < threshold { return [] }
    return after.changes(from: before).filter { row in
      guard !row.aggregate && Self.safeName(row.name) && row.change > 0 else { return false }
      return !individual
        || (row.change >= threshold
          && (contains.isEmpty || row.name.localizedCaseInsensitiveContains(contains)))
    }
  }

  mutating func evaluate(_ snapshots: [StorageSnapshot]) {
    let old = event
    event = nil
    guard enabled, valid else { return }
    var matches = snapshots.reversed().lazy.filter { [root] in $0.root == root }.makeIterator()
    guard let after = matches.next(), let before = matches.next(),
      before.id != after.id, before.date <= after.date,
      before.summary.skipped == 0, after.summary.skipped == 0
    else { return }
    let change: Int64
    if individual {
      guard let largest = candidates(from: before, to: after).first else { return }
      change = largest.change
    } else {
      change = after.summary.total - before.summary.total
      guard change >= threshold else { return }
    }
    event = Event(
      before: before.id, after: after.id, date: after.date, change: change,
      dismissed: old?.after == after.id && old?.dismissed == true)
  }
}

struct GrowthRules: Sendable {
  static let capacity = 12
  let history: URL
  init(history: URL = History.file) { self.history = history }
  var file: URL { history.appendingPathExtension("rules") }
  private var invalid: ToolError {
    ToolError("Growth rules couldn’t be verified. Check permissions for the local history folder.")
  }

  func load() throws -> [GrowthRule] {
    if !FileManager.default.fileExists(atPath: file.path) { return [] }
    try Background.secure(file)
    let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard bytes > 0, bytes <= 128 * 1024 else { throw invalid }
    let rules = try JSONDecoder().decode([GrowthRule].self, from: Data(contentsOf: file))
    guard rules.count <= Self.capacity, Set(rules.map(\.root)).count == rules.count,
      rules.allSatisfy(\.valid)
    else { throw invalid }
    return rules
  }

  private func write(_ rules: [GrowthRule]) throws {
    let data = try JSONEncoder().encode(rules)
    guard data.count <= 128 * 1024 else { throw invalid }
    if history == History.file {
      try Background.store(data, at: file)
    } else {
      try Background.secure(file, allowMissing: true)
      try data.write(to: file, options: .atomic)
      try Background.secure(file)
    }
  }

  // History.save holds the same lock in the scheduled helper and the desktop.
  fileprivate func refresh(_ snapshots: [StorageSnapshot]) throws {
    let existing = try load()
    guard !existing.isEmpty else { return }
    var next = existing
    for i in next.indices { next[i].evaluate(snapshots) }
    if next != existing { try write(next) }
  }

  enum Change: Sendable {
    case save(GrowthRule)
    case remove(String)
    case dismiss(String, UUID, Bool)
  }
  @discardableResult func apply(_ change: Change) throws -> [GrowthRule] {
    try History.withLock(history) {
      var rules = try load()
      switch change {
      case .save(var rule):
        guard rule.valid else { throw invalid }
        rules.removeAll { $0.root == rule.root }
        guard rules.count < Self.capacity else {
          throw ToolError("Remove a rule before adding another folder. The limit is 12.")
        }
        rule.event = nil
        rule.evaluate(try History.load(history))
        rules.append(rule)
      case .remove(let root):
        rules.removeAll { $0.root == root }
      case .dismiss(let root, let after, let value):
        guard let i = rules.firstIndex(where: { $0.root == root && $0.event?.after == after })
        else { throw ToolError("A newer snapshot is available. Refresh to review it.") }
        rules[i].event?.dismissed = value
      }
      try write(rules)
      return rules
    }
  }
}
