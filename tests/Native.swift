import Foundation

@main
struct Tests {
  @MainActor static func main() async throws {
    let fm = FileManager.default
    let id = "McClean-Test-" + UUID().uuidString
    let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/tests")
      .appendingPathComponent(id)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    try featureTests(root.appendingPathComponent("features"))
    try await repeatedCleanup(root.appendingPathComponent("cleanup"))
    let a = root.appendingPathComponent("a.txt")
    let b = root.appendingPathComponent(id + ".txt")
    let data = Data("Disposable McClean test".utf8)
    try data.write(to: a)
    try data.write(to: b)
    try Background.secure(a)
    let unsafe = root.appendingPathComponent("link")
    try fm.createSymbolicLink(at: unsafe, withDestinationURL: a)
    precondition((try? Background.secure(unsafe, allowMissing: true)) == nil)
    try fm.removeItem(at: unsafe)
    try fm.linkItem(at: a, to: unsafe)
    precondition((try? Background.secure(unsafe)) == nil)
    try fm.removeItem(at: unsafe)
    precondition((try? Background.secure(root)) == nil)
    let model = Model()
    model.page = .duplicates
    model.report = try Worker().run(["duplicates", root.path])
    precondition(model.items.count == 2 && model.selected.isEmpty)
    model.selectCopies()
    precondition(model.chosen.count == 1)
    let target = model.chosen[0]
    let keeper = model.items.first { $0.id != target.id }!
    model.toggle(keeper)
    precondition(model.chosen.count == 1 && model.notice != nil)
    precondition(target.unchanged && keeper.unchanged)
    var moved = [URL]()
    let failures = try Model.move([target], keeping: [keeper]) { moved.append($0) }
    precondition(failures.isEmpty && moved == [target.url])
    try Data("changed".utf8).write(to: keeper.url)
    do {
      _ = try Model.move([target], keeping: [keeper]) { _ in fatalError("Should not move") }
      fatalError("Accepted a modified keeper")
    } catch is ScanError {}
    precondition(fm.fileExists(atPath: target.path))
    print("Native checks passed: helper, selection, verification and changed copies.")
    let response = Data(
      #"{"casks":[{"name":"ordinary","installed_versions":["1"],"current_version":"2"},{"name":"pinned","pinned":true,"installed_versions":["1"],"current_version":"2"},{"name":"--all","installed_versions":["1"],"current_version":"2"}]}"#
        .utf8)
    let allowed = try Updates.parse(response)
    precondition(allowed.map(\.name) == ["ordinary"])
    let info = Data(
      #"{"casks":[{"token":"ordinary","tap":"homebrew/cask","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","artifacts":[{"app":["Demo.app"]}]}]}"#
        .utf8)
    var calls = [[String]]()
    func simulated(_ path: String, _ args: [String]) throws -> Data {
      calls.append(args)
      return info
    }
    _ = Updates.install(
      allowed, automatic: true, run: simulated, executable: "/demo/brew",
      protect: { _, perform in try perform() }, running: [])
    precondition(calls.last == ["upgrade", "--cask", "ordinary"])
    calls = []
    _ = Updates.install(
      allowed, automatic: true, run: simulated, executable: "/demo/brew",
      protect: { _, perform in try perform() },
      running: ["/Applications/Demo.app"])
    precondition(calls.count == 1)
    calls = []
    _ = Updates.install(
      allowed, automatic: true, run: simulated, executable: "/demo/brew",
      protect: { _, _ in throw ToolError("Backup failed") }, running: [])
    precondition(calls.count == 1)
    for change in [
      ("homebrew/cask", "other/tap"), ("app\"", "pkg\""),
      (String(repeating: "a", count: 64), "no_check"),
    ] {
      let changed = String(decoding: info, as: UTF8.self).replacingOccurrences(
        of: change.0, with: change.1)
      let rejected = try Updates.automaticTargets(Data(changed.utf8), name: "ordinary")
      precondition(rejected.isEmpty)
    }
    let helper = "/example folder/daily-updates"
    let plist =
      try PropertyListSerialization.propertyList(from: DailyJob.configuration(helper), format: nil)
      as! [String: Any]
    precondition(plist["ProgramArguments"] as? [String] == [helper])
    precondition((plist["StartCalendarInterval"] as? [[String: Int]]) == DailyJob.hours)
    let cloud = Item(
      path: target.path, kind: "Downloaded", token: target.token, identity: target.identity,
      bytes: target.bytes, modified: target.modified, directory: false, complete: true, group: nil)
    var evicted = [URL]()
    let denied = try Cloud.evict([cloud], eligible: { _ in false }, evict: { evicted.append($0) })
    precondition(denied == [cloud.path] && evicted.isEmpty)
    let accepted = try Cloud.evict([cloud], eligible: { _ in true }, evict: { evicted.append($0) })
    precondition(accepted.isEmpty && evicted == [cloud.url])
    precondition(!Cloud.inside(Cloud.iCloud.path + "-other/name", Cloud.iCloud))
    let ordinary = try Cloud.eligible(cloud.url)
    precondition(!ordinary)
    let inventory = try Maintenance.parseBrew(
      Data(
        #"{"formulae":[{"name":"ripgrep","installed_versions":["1"],"current_version":"2","pinned":false},{"name":"gh","installed_versions":["1"],"current_version":"2","pinned":true}],"casks":[]}"#
          .utf8))
    precondition(inventory.count == 1 && inventory.first?.source == .formula)
    let node = try Maintenance.parseNPM(
      Data(
        #"{"@scope/tool":{"current":"1.0.0","wanted":"1.0.1"},"npm":{"current":"1.0.0","wanted":"1.0.1"},"--evil":{"current":"1.0.0","wanted":"1.0.1"}}"#
          .utf8))
    precondition(node.count == 1 && node.first?.name == "@scope/tool")
    precondition(Maintenance.npmSpec("ok", "file:local") == nil)
    var policy = UpdatePolicy()
    precondition(!policy.allows(inventory[0]))
    policy.install = [.formula, .npm]
    precondition(policy.allows(inventory[0]) && !policy.allows(node[0]))
    policy.excluded.insert(inventory[0].id)
    precondition(!policy.allows(inventory[0]))
    let remote = RemoteFile(
      Name: "report final.txt", Size: 30, ModTime: "2026-12-20", IsDir: false, remoteID: "123")
    var actions = [[String]]()
    func simulatedRemote(_ provider: Provider, _ args: [String]) throws -> Data {
      actions.append(args)
      if args.contains("--stat") { return try JSONEncoder().encode(remote) }
      return try JSONEncoder().encode([remote])
    }
    for provider in Provider.allCases {
      let removed = try Remote.remove(provider, ["A"], files: [remote], run: simulatedRemote)
      precondition(removed == 1)
      precondition(
        actions.last?.prefix(2) == ["deletefile", provider.prefix + "A/report final.txt"])
    }
    let secondRemote = RemoteFile(
      Name: "next.txt", Size: 1, ModTime: "today", IsDir: false, remoteID: "124")
    var removed = [String]()
    do {
      _ = try Remote.remove(.drive, [], files: [remote, secondRemote]) { _, args in
        if args.first == "deletefile" {
          removed.append(args[1])
          return Data()
        }
        if args.contains("--stat") {
          if args[1].hasSuffix(secondRemote.Name) { throw ToolError("Unavailable") }
          return try JSONEncoder().encode(remote)
        }
        return try JSONEncoder().encode([remote, secondRemote])
      }
      fatalError("Partial removal was not reported")
    } catch let partial as PartialRemoteRemoval {
      precondition(partial.removed == [remote.id] && removed.count == 1)
    }
    let changed = RemoteFile(
      Name: remote.Name, Size: 32, ModTime: "yesterday", IsDir: false, remoteID: "123")
    actions = []
    do {
      _ = try Remote.remove(.drive, ["A"], files: [changed], run: simulatedRemote)
      fatalError("Changed remote accepted")
    } catch is ToolError {}
    precondition(!actions.contains(where: { $0.contains("deletefile") }))
    do {
      _ = try Remote.location(.dropbox, [".."])
      fatalError("Accepted path traversal")
    } catch is ToolError {}
    do {
      _ = try Remote.list(
        .onedrive, [], run: { _, _ in try JSONEncoder().encode([remote, remote]) })
      fatalError("Ambiguous ID accepted")
    } catch is ToolError {}
    print(
      "Native checks passed: formula pins, npm validation, exclusions and cloud request safety.")
    if CommandLine.arguments.contains("--check-live") {
      let candidates = try Updates.check()
      print("Homebrew read-only check returned", candidates.count, "updates.")
      let report = try Worker().run(["malware", root.path])
      print("Loaded", report.signatures ?? 0, "rules. Scanned", report.visited, "files.")
      precondition(report.visited == 2 && report.items.isEmpty && (report.signatures ?? 0) > 0)
    }
    print("Native checks passed: updater filtering, job format and cloud sync guards.")
    if CommandLine.arguments.contains("--exercise-trash") {
      let result = try Worker().run(["large", root.path, "1"])
      let file = result.items.first { $0.path == b.path }!
      var trashed: NSURL?
      let errors = try Model.move([file], keeping: []) { url in
        precondition(url.path == b.path)
        try fm.trashItem(at: url, resultingItemURL: &trashed)
      }
      precondition(
        errors.isEmpty && !fm.fileExists(atPath: b.path) && fm.fileExists(atPath: a.path))
      print("Verified moving disposable fixture to Trash.")
      if let url = trashed as URL? {
        do {
          try fm.moveItem(at: url, to: b)
          print("Restored fixture before teardown.")
        } catch { print("Test file remains in Trash: " + b.lastPathComponent) }
      }
    }
  }
}

@MainActor func featureTests(_ root: URL) throws {
  let fm = FileManager.default
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let project = root.appendingPathComponent("app")
  let modules = project.appendingPathComponent("node_modules")
  try fm.createDirectory(at: modules, withIntermediateDirectories: true)
  try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
  let file = modules.appendingPathComponent("foo")
  try Data("hello".utf8).write(to: file)
  try fm.setAttributes(
    [.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: modules.path)
  let model = Model()
  model.go(.developer)
  model.report = try Worker().run(["developer", root.path])
  precondition(model.items.count == 1 && model.items[0].bytes == 5 && model.chosen.isEmpty)
  model.devAge = 30
  precondition(model.filtered.isEmpty)
  let first = try History.capture(root.path)
  let other = root.appendingPathComponent("another")
  try Data("other".utf8).write(to: other)
  try Data("hello again".utf8).write(to: file)
  let second = try History.capture(root.path)
  let rows = second.changes(from: first)
  precondition(
    rows.count == 2 && rows[0].change == 6 && rows[1].before == nil && second.summary.total == 18)
  precondition(first.changes(from: second).last?.after == nil)
  let limited = StorageSnapshot(
    id: UUID(), date: Date(), root: root.path, free: nil,
    summary: .init(entries: ["new": 10], other: 5, omitted: 1, skipped: 0, visited: 3))
  let mixed = limited.changes(from: first)
  precondition(mixed.count == 1 && mixed[0].aggregate && mixed[0].change == 8)
  let store = root.appendingPathComponent("history.json")
  for _ in 0..<31 { try History.save(first, at: store) }
  let history = try History.save(second, at: store)
  precondition(history.count == 30 && history.last?.id == second.id)
  let empty = try History.save(nil, at: store)
  precondition(empty.isEmpty)
  let image = "sha256:" + String(repeating: "a", count: 64) + "\t86MB\t3 days ago\n"
  precondition(DockerImages.parse(Data((image + image + "bad\t1MB\tdate").utf8)).count == 1)
  precondition(QuietTime.building(" /usr/bin/clang\nTerminal"))
  precondition(
    !QuietTime.building(" /usr/bin/makeup\n/Applications/Cargo.app/Contents/MacOS/Cargo"))
  let legacy = try JSONDecoder().decode(
    UpdatePolicy.self, from: Data(#"{"install":[],"excluded":[],"refreshBrew":false}"#.utf8))
  precondition(legacy.quiet)
  _ = QuietTime.reason
  var battery = PowerReport()
  battery.add("2026-12-22 23:59:01 +0530 Sleep Entering Sleep Using BATT (Charge:89%)")
  battery.add("2026-12-23 01:03:01 +0530 DarkWake from sleep Using BATT (Charge:82%)")
  battery.add(
    "2026-12-23 01:03:01 +0530 Assertions PID 91(Demo) Released PreventUserIdleSystemSleep example 00:32:19 id:0x"
  )
  battery.add("   pid 91(Demo): [0x0] 00:01:30 PreventSystemSleep named: Test")
  precondition(
    battery.first == 89 && battery.last == 82 && battery.wakes == 1
      && battery.ranking.first?.longest == 1939 && battery.ranking.first?.events == 2)
  precondition(
    Audit.permissions(["NSCameraUsageDescription": "Capture", "Other": "Ignore"]) == ["Camera"])
  let source = root.appendingPathComponent("Source.app")
  let copy = root.appendingPathComponent("Backup.app")
  try fm.createDirectory(at: source, withIntermediateDirectories: false)
  let payload = source.appendingPathComponent("data")
  try Data("before".utf8).write(to: payload)
  try Rollback.clone(source, copy)
  try Data("after".utf8).write(to: payload)
  do {
    try Rollback.exchange(copy, source, existing: false)
    fatalError("Overwrote existing app")
  } catch is ToolError {}
  try Rollback.exchange(copy, source, existing: true)
  let restored = try Data(contentsOf: payload)
  let displaced = try Data(contentsOf: copy.appendingPathComponent("data"))
  precondition(restored == Data("before".utf8) && displaced == Data("after".utf8))
  precondition(!Rollback.allowed(source))
  do {
    _ = try Rollback.identity(source)
    fatalError("Accepted unsigned source")
  } catch {}
  print(
    "Native checks passed: developer age, storage deltas and retention, Docker, idle policy, power records, privacy, bundle cloning and atomic restore."
  )
  if CommandLine.arguments.contains("--power-test") {
    let live = try PowerReport.load(overnight: false)
    let overnight = try PowerReport.load(overnight: true)
    print(
      "Found", live.blockers.count, "current sleep blockers and", overnight.wakes,
      "overnight wakes.")
  }
}

@MainActor private func repeatedCleanup(_ root: URL) async throws {
  let fm = FileManager.default
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  func write(_ path: String, _ content: String) throws {
    let url = root.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(content.utf8).write(to: url)
  }
  for name in ["Alpha", "Beta", "Gamma", "Delta", "Locked"] {
    try write(name + "/Cargo.toml", "[package]")
    try write(name + "/target/.rustc_info.json", "{}")
    try write(name + "/target/debug/sample", name)
  }
  try write("Locked/target/.env", "private")
  try write("Web/package.json", "{}")
  try write("Web/node_modules/example/file", "library")
  let model = Model()
  model.go(.developer)
  model.folder = root
  let initial = try Worker().run(["developer", root.path])
  model.report = initial
  model.filter = "Rust builds"
  model.query = "target"
  let first = initial.items.first { $0.path.contains("/Alpha/") }!
  model.toggle(first)
  model.go(.developer)
  precondition(model.chosen.count == 1 && model.review.rows.count == 5)
  model.scan()
  model.cancelScan()
  precondition(model.chosen.count == 1 && model.review.rows.count == 5)

  func batch(fail: String? = nil) async throws {
    model.trash { url in
      guard url.path.hasPrefix(root.path + "/") else { fatalError("Escaped fixture") }
      let name = url.deletingLastPathComponent().lastPathComponent
      if name == fail { throw ScanError("Simulated permission failure") }
      try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("moved-" + name))
    }
    for _ in 0..<1000 where model.working { try await Task.sleep(for: .milliseconds(10)) }
    precondition(!model.working && !model.scanning && model.report?.visited == initial.visited)
  }
  try await batch()
  precondition(model.chosen.isEmpty && model.receipt != nil && model.notice == nil)
  precondition(model.query == "target" && model.filter == "Rust builds")
  precondition(model.review.rows.count == 4 && model.review.bytes == model.filtered.total)
  precondition(!fm.fileExists(atPath: first.path))
  precondition(fm.fileExists(atPath: root.appendingPathComponent("Alpha/Cargo.toml").path))
  model.selectVisible()
  precondition(model.chosen.count == 3)
  model.selectVisible()
  precondition(model.chosen.isEmpty)
  model.selectVisible()
  model.query = "no-such-project"
  precondition(model.review.rows.isEmpty && model.chosen.count == 3)
  model.query = "target"
  model.changeScope(1)
  precondition(model.report == nil && model.chosen.isEmpty)
  model.changeScope(2)
  model.changeScope(0)
  precondition(
    model.review.rows.count == 4 && model.query == "target" && model.filter == "Rust builds")
  precondition(model.selected.isEmpty && model.receipt != nil)
  model.selectVisible()
  try await batch(fail: "Beta")
  precondition(model.review.rows.count == 2 && model.chosen.count == 1)
  precondition(model.chosen.first!.path.contains("/Beta/") && model.notice != nil)
  model.notice = nil
  try write("Beta/target/debug/sample", "recompiled")
  try await batch()
  precondition(model.notice != nil && model.selected.isEmpty && model.stale.count == 1)
  model.resetFilters()
  model.selectVisible()
  precondition(model.chosen.count == 1 && model.chosen.first?.kind == "Node dependencies")
  try await batch()
  precondition(model.items.count == 2 && model.items.allSatisfy(model.locked))

  let copies = root.appendingPathComponent("Copies")
  for name in ["a", "b", "c"] { try write("Copies/" + name, "duplicate") }
  model.go(.duplicates)
  model.report = try Worker().run(["duplicates", copies.path])
  precondition(model.items.count == 3)
  let paths = model.items
  model.finishCleanup([paths[0]], failures: [], local: false, cloud: false)
  precondition(model.items.count == 2)
  model.finishCleanup([paths[1]], failures: [], local: false, cloud: false)
  precondition(model.report != nil && model.items.isEmpty && model.review.groups.isEmpty)

  model.go(.cloud)
  model.report = initial
  model.finishCleanup([first], failures: [], local: true, cloud: true)
  precondition(
    model.items.count == initial.items.count - 1 && model.receipt?.contains("iCloud") == true)
  print(
    "Repeated cleanup passed with staged moves, partial failure, changed files, duplicate groups and local eviction state."
  )
}
