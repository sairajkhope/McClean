import Foundation

@MainActor func spaceIndexTests() async throws {
  let fm = FileManager.default
  let base = URL(fileURLWithPath: fm.currentDirectoryPath)
    .appendingPathComponent("build/tests/index-\(UUID().uuidString)", isDirectory: true)
  try fm.createDirectory(at: base, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: base) }
  func write(_ path: String, count: Int) throws {
    let url = base.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 42, count: count).write(to: url)
  }
  try write("Café/Subtree/nested", count: 10)
  try write("Café-other/x", count: 11)
  try write("Links/data", count: 2)
  try fm.linkItem(
    at: base.appendingPathComponent("Links/data"), to: base.appendingPathComponent("second"))
  try write("plain", count: 3)
  // Let creation events reach the daemon before attaching a live fixture stream.
  try await Task.sleep(for: .milliseconds(120))
  let index = SpaceIndex(minimumVisited: 0)
  defer { index.reset() }
  func read(force: Bool = false) async throws -> SpaceIndex.Result {
    let current = try await index.scan(folder: base, worker: Worker(), force: force)
    let fresh = try Worker().run(["space", base.path])
    precondition(current.report.skipped == fresh.skipped)
    precondition(current.report.items.map(\.path) == fresh.items.map(\.path))
    precondition(current.report.items.map(\.bytes) == fresh.items.map(\.bytes))
    precondition(current.report.items.map(\.token) == fresh.items.map(\.token))
    return current
  }
  let first = try await read()
  precondition(first.reused == 0)
  precondition(first.report.items.first { $0.name == "Links" }?.reusable != true)
  let second = try await read()
  let available = second.reused != 0
  if available {
    precondition(second.reused == 2 && second.report.visited < first.report.visited)
  }
  // Writing a nested file changes no top-level directory timestamp.
  try write("Café/Subtree/nested", count: 120)
  // The cleanup verifier never trusts the index, even when a stale token
  // comes straight from a refreshed report.
  let stale = second.report.items.filter { $0.name == "Café" }
  precondition(stale.count == 1)
  let verified = try Worker().run(["verify"], verify: stale)
  precondition(verified.items.isEmpty)
  let changed = try await read()
  precondition(changed.reused <= 1)
  try write("plain", count: 30)
  try write("New/file", count: 6)
  try fm.removeItem(at: base.appendingPathComponent("Café-other"))
  _ = try await read()
  try fm.moveItem(at: base.appendingPathComponent("New"), to: base.appendingPathComponent("Moved"))
  _ = try await read()
  let forced = try await read(force: true)
  precondition(forced.reused == 0)
  index.reset()
  let cleared = try await read()
  precondition(cleared.reused == 0)
  let child = base.appendingPathComponent("Moved", isDirectory: true)
  let moved = try await index.scan(folder: child, worker: Worker())
  precondition(moved.reused == 0 && moved.report.items.count == 1)
  let cancelled = Worker()
  cancelled.cancel()
  do {
    _ = try await index.scan(folder: base, worker: cancelled)
    fatalError("Accepted a cancelled scan")
  } catch is CancellationError {}
  let next = try await read()
  precondition(next.reused == 0)
  print(
    available
      ? "Incremental storage checks passed with live filesystem events."
      : "Storage fallback checks passed. No incremental reuse on this volume.")
  if let path = ProcessInfo.processInfo.environment["MCCLEAN_INDEX_BENCH_FOLDER"] {
    try await timeSpaceIndex(URL(fileURLWithPath: path, isDirectory: true))
  }
}

@MainActor private func timeSpaceIndex(_ folder: URL) async throws {
  let index = SpaceIndex()
  defer { index.reset() }
  var full = [Double]()
  var refresh = [Double]()
  var visits = (0, 0)
  var reused = 0
  for i in 0...9 {
    var all = [String]()
    for bypass in [true, false] {
      let start = ProcessInfo.processInfo.systemUptime
      let result = try await index.scan(folder: folder, worker: Worker(), force: bypass)
      let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
      let rows = result.report.items.map { "\($0.bytes) \($0.token) \($0.path)" }
      precondition(result.report.skipped == 0)
      if bypass {
        precondition(result.reused == 0)
        visits.0 = result.report.visited
        all = rows
        if i > 0 { full.append(elapsed) }
      } else {
        precondition(all == rows && result.reused > 0)
        visits.1 = result.report.visited
        reused = result.reused
        if i > 0 { refresh.append(elapsed) }
      }
    }
  }
  print(
    "Space index median wall ms, nine pairs. Full", full.sorted()[4],
    "refresh", refresh.sorted()[4], "visits", visits, "folders reused", reused)
}
