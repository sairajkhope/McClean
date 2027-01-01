import Foundation

@main
struct Tests {
  @MainActor static func main() async throws {
    menuTests()
    exclusionTests()
    searchTests()
    try await spaceIndexTests()
    try await smartTests()
    try await automaticTests()
    try await careTests()
    try await treemapTests()
    try await vendorTests()
    try await growthTests()
    try await remoteTests()
    try await environmentTests()
    try await photoTests()
    try await protectionTests()
    try await deepTests()

    precondition(Brand.name == "Lightning McClean")
    let bolt = Brand.bolt(in: CGRect(x: 0, y: 0, width: 100, height: 100))
    precondition(!bolt.isEmpty)
    precondition(abs(bolt.boundingBoxOfPath.width - 68) < 0.001)
    precondition(abs(bolt.boundingBoxOfPath.height - 92) < 0.001)
    // The rebrand must not strand existing history, schedules, or preferences.
    precondition(Background.support.lastPathComponent == "McClean")
    precondition(Background.guardLabel == "org.mcclean.file-monitor")
    precondition(DailyJob.label == "org.mcclean.daily-updates")
    for page in Page.allCases {
      let route = MenuDestination(page)
      precondition(MenuDestination(arguments: ["app"] + route.arguments) == route)
    }
    for route in [MenuDestination(.updates, .daily), MenuDestination(.malware, .matches)] {
      precondition(MenuDestination(arguments: ["app"] + route.arguments) == route)
    }
    precondition(
      MenuDestination(arguments: ["app", "--companion-open", "Overview", "daily"]) == nil)
    precondition(
      MenuDestination(arguments: ["app", "--companion-open", "Overview", "matches"]) == nil)
    precondition(MenuDestination(arguments: ["app", "--companion-open", "/tmp", "page"]) == nil)
    precondition(
      MenuDestination(arguments: ["app", "--companion-open", "Overview", "page", "extra"]) == nil)
    let fm = FileManager.default
    let id = "McClean-Test-" + UUID().uuidString
    let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/tests")
      .appendingPathComponent(id)
    try fm.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: root) }
    try featureTests(root.appendingPathComponent("features"))
    try await workflowTests(root.appendingPathComponent("workflows"))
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
    let alias = root.appendingPathComponent("alias", isDirectory: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: root)
    precondition(Background.physicalPath(alias) == root.path)
    precondition((try? Background.secure(alias.appendingPathComponent("a.txt"))) == nil)
    let dotted = URL(fileURLWithPath: root.path + "/../" + id + "/a.txt")
    precondition((try? Background.secure(dotted)) == nil)
    try fm.removeItem(at: alias)
    try fm.linkItem(at: a, to: unsafe)
    precondition((try? Background.secure(unsafe)) == nil)
    try fm.removeItem(at: unsafe)
    precondition((try? Background.secure(root)) == nil)
    let model = Model()
    model.page = .duplicates
    model.report = try Worker().run(["duplicates", root.path])
    precondition(model.items.count == 2 && model.selected.isEmpty)
    model.query = id + ".txt"
    precondition(model.review.rows.count == 2)
    model.query = ""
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
      try restoreTarget(in: root.appendingPathComponent("projects"))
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
  model.toggle(paths[0])
  model.selectCopies()
  precondition(model.selected.count == 2 && !model.selected.contains(paths[1].id))
  model.toggle(paths[1])
  precondition(model.selected.count == 2 && model.notice != nil)
  model.notice = nil
  model.resetSelection()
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

@MainActor private func workflowTests(_ root: URL) async throws {
  func waitUntil(_ ready: () -> Bool) async throws {
    for _ in 0..<1000 where !ready() { try await Task.sleep(for: .milliseconds(5)) }
    precondition(ready(), "Workflow did not finish")
  }
  let child = root.appendingPathComponent("Child")
  try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
  for mb in [11, 51, 101] {
    let file = child.appendingPathComponent("File-\(mb)")
    try Data().write(to: file)
    let handle = try FileHandle(forWritingTo: file)
    try handle.truncate(atOffset: UInt64(mb * 1_000_000))
    try handle.close()
  }
  let model = Model()
  model.go(.space)
  model.folder = root
  model.scan()
  try await waitUntil { !model.scanning }
  precondition(model.items.count == 1 && model.notice == nil)
  model.query = "Child"
  model.explore(child)
  try await waitUntil { !model.scanning }
  precondition(model.canGoBack && model.folder == child && model.query.isEmpty)
  model.back()
  precondition(
    model.folder == root && model.query == "Child" && model.showingSnapshot && !model.scanning)
  model.explore(child)
  model.cancelScan()
  precondition(model.folder == root && model.review.rows.count == 1)
  model.go(.large)
  model.folder = child
  model.scan()
  try await waitUntil { !model.scanning }
  precondition(model.review.rows.count == 2)
  model.toggle(model.items.min(by: { $0.bytes < $1.bytes })!)
  model.setThreshold(100)
  precondition(!model.scanning && model.review.rows.count == 1 && model.selected.count == 1)
  model.setThreshold(10)
  precondition(model.scanning)
  model.cancelScan()
  precondition(model.threshold == 100 && model.chosen.count == 1)
  model.resetFilters()
  precondition(model.threshold == 50 && model.review.rows.count == 2)
  model.setThreshold(10)
  try await waitUntil { !model.scanning }
  precondition(model.review.rows.count == 3 && model.selected.isEmpty)
  model.go(.cloud)
  precondition(model.driveUnavailable && model.localOnly && !model.canGoBack)

  let remote = RemoteModel()
  remote.rows = ["Archive", "Code"].map {
    RemoteFile(Name: $0, Size: 1, ModTime: "", IsDir: false, remoteID: $0)
  }
  remote.selection = ["Archive"]
  remote.query = "code"
  precondition(remote.visible.map(\.Name) == ["Code"] && remote.chosen.map(\.Name) == ["Archive"])
  remote.rows.removeLast()
  precondition(remote.visible.isEmpty)
  remote.reset()
  precondition(remote.visible.isEmpty && remote.chosen.isEmpty && !remote.loaded)

  let updates = UpdateModel()
  let first = Change(source: .formula, name: "Tool", current: "1", latest: "2")
  let second = Change(source: .npm, name: "Editor", current: "2", latest: "3")
  let changed = Change(source: .npm, name: "Editor", current: "2", latest: "4")
  updates.check { ([first, second], "Fixture") }
  try await waitUntil { !updates.busy }
  updates.selected = [first.id, second.id]
  precondition(updates.counts[.formula] == 1 && updates.counts[.npm] == 1)
  updates.filter = .formula
  precondition(updates.visible.map(\.id) == [first.id])
  updates.filter = nil
  updates.query = "editor"
  precondition(updates.visible.map(\.id) == [second.id])
  updates.check { ([first, changed], "Fixture") }
  try await waitUntil { !updates.busy }
  precondition(updates.selected == [first.id])
  updates.check {
    while !Task.isCancelled { Thread.sleep(forTimeInterval: 0.001) }
    return ([], "Discard")
  }
  try await waitUntil { updates.checking }
  updates.cancelCheck()
  try await waitUntil { !updates.busy }
  precondition(updates.apps.count == 2 && updates.selected == [first.id])
  var battery = PowerReport()
  battery.add("2026-12-23 21:14:33 +0530 Assertions PID 91(Demo) Created PreventSystemSleep")
  precondition(battery.ranking.first?.longest == 0)
  print("Navigation, thresholds, cloud selection, update cancellation and sleep durations passed.")
}

@MainActor private func searchTests() {
  precondition(Set(Page.tools(matching: "")) == Set(Page.allCases))
  precondition(Page.tools(matching: "cargo") == [.developer])
  precondition(Page.tools(matching: "google DRIVE") == [.remote])
  precondition(Page.tools(matching: "restore").first == .updates)
  let model = Model()
  model.page = .large
  func row(_ path: String, _ kind: String) -> Item {
    Item(path: path, kind: kind, token: "", identity: "", bytes: 60_000_000, modified: 0,
      directory: false, complete: true, group: nil)
  }
  let rows = [row("/a/café.swift", "Project files"), row("/a/CAFETERIA", "Images")]
  model.report = Report(items: rows, skipped: 0, visited: 2, millis: 0, signatures: nil)
  model.query = "CAFE"
  precondition(model.review.rows.count == 2)
  model.threshold = 100
  precondition(model.review.rows.isEmpty)
  model.threshold = 50
  model.query += "   proj"
  precondition(model.review.rows.map(\.path) == [rows[0].path])
  model.query = "cafe"
  precondition(model.review.rows.count == 2)
  model.filter = "Images"
  precondition(model.review.rows.map(\.path) == [rows[1].path])
  model.report = Report(items: rows.reversed(), skipped: 0, visited: 2, millis: 0, signatures: nil)
  model.query = "cafeteria"
  precondition(model.review.rows.map(\.path) == [rows[1].path])
  model.resetFilters()
  precondition(model.review.rows.count == 2)
  var fallback = ResultSearch(budget: 1)
  precondition(fallback.matching(rows, "cafe .SWIFT") == [0])
  precondition(fallback.matching(rows, "unknown").isEmpty)
}

// Optional end-to-end Finder recovery test, confined to two generated projects.
@MainActor private func restoreTarget(in root: URL) throws {
  let fm = FileManager.default
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  for name in ["Source-A", "Source-B"] {
    let project = root.appendingPathComponent(name)
    try fm.createDirectory(
      at: project.appendingPathComponent("target"), withIntermediateDirectories: true)
    for part in ["Cargo.toml", "target/.rustc_info.json", "target/Test.bin"] {
      try Data("Disposable".utf8).write(to: project.appendingPathComponent(part))
    }
  }
  let model = Model()
  model.go(.developer)
  model.folder = root
  model.report = try Worker().run(["developer", root.path])
  let all = model.items
  precondition(all.count == 2)
  model.toggle(all[0])
  model.query = "hidden"
  precondition(model.chosen.count == 1 && model.review.rows.isEmpty)
  model.confirm = true
  precondition(model.chosen.first?.path == all[0].path)
  model.confirm = false
  model.query = ""
  var trashed: NSURL?
  let failed = try Model.move([all[0]], keeping: []) { url in
    precondition(url.path.hasPrefix(root.path + "/") && url.lastPathComponent == "target")
    try fm.trashItem(at: url, resultingItemURL: &trashed)
  }
  guard let original = trashed as URL? else { fatalError("Fixture move failed") }
  model.finishCleanup([all[0]], failures: failed, local: false, cloud: false)
  model.toggle(all[1])
  let selected = model.chosen.map(\.id)
  try fm.moveItem(at: original, to: all[0].url)
  precondition(failed.isEmpty && selected == [all[1].id] && !model.scanning)
  let restored = try Data(contentsOf: all[0].url.appendingPathComponent("Test.bin"))
  precondition(restored == Data("Disposable".utf8))
  print("Disposable target restored. Second project selectable without a rescan.")
}
