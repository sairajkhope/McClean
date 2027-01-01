import Foundation

@MainActor func protectionTests() async throws {
  let fm = FileManager.default
  let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
    "build/Test-Quarantine-" + UUID().uuidString)
  let vault = Quarantine(base: root)
  let downloads = root.appendingPathComponent("Downloads")
  let input = downloads.appendingPathComponent("Fixture test & notes.txt")
  let example = Data("Harmless test marker".utf8)
  let none = CleanupExclusions([])
  try fm.createDirectory(at: downloads, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(
    at: vault.directory.deletingLastPathComponent(), withIntermediateDirectories: true)
  let initial = try vault.list()
  precondition(initial.records.isEmpty)
  func item(_ url: URL) throws -> Item {
    let report = try Worker().run(["large", downloads.path, "1"])
    guard let row = report.items.first(where: { $0.path == url.path }) else {
      throw ToolError("Missing generated test input")
    }
    return row
  }
  func rejected<T>(_ block: () throws -> T) {
    do {
      _ = try block()
      fatalError("Expected quarantine rejection")
    } catch {}
  }
  let consent = Date().addingTimeInterval(-1)
  try example.write(to: input)
  let before = try item(input)
  try example.write(to: input)
  rejected { try vault.isolate(before, exclusions: none) }
  let approved = try item(input)
  rejected { try vault.isolate(approved, exclusions: CleanupExclusions([downloads.path])) }
  rejected { try vault.isolate(approved, exclusions: none, since: Date().addingTimeInterval(10)) }
  rejected { try vault.isolate(approved, exclusions: none, stillAllowed: { false }) }
  precondition(fm.fileExists(atPath: input.path))
  let record = try vault.isolate(approved, exclusions: none, since: consent)
  let broken = vault.directory.appendingPathComponent("incomplete.hold")
  try example.write(to: broken)
  let stored = try vault.list()
  precondition(stored.unreadable == 1)
  try fm.removeItem(at: broken)
  precondition(stored.records == [record] && record.automatic && !fm.fileExists(atPath: input.path))
  let held = vault.directory.appendingPathComponent(record.held)
  var state = stat()
  precondition(lstat(held.path, &state) == 0 && state.st_mode & 0o777 == 0o600)
  precondition(lstat(vault.directory.path, &state) == 0 && state.st_mode & 0o777 == 0o700)
  let other = Data("Replacement".utf8)
  try other.write(to: input)
  rejected { try vault.restore(record) }
  let unchanged = try Data(contentsOf: input)
  precondition(unchanged == other)
  try fm.removeItem(at: input)
  let target = root.appendingPathComponent("other")
  try other.write(to: target)
  try fm.createSymbolicLink(at: input, withDestinationURL: target)
  rejected { try vault.restore(record) }
  try fm.removeItem(at: input)
  let prior = root.appendingPathComponent("Original")
  try fm.moveItem(at: downloads, to: prior)
  try fm.createSymbolicLink(at: downloads, withDestinationURL: prior)
  rejected { try vault.restore(record) }
  try fm.removeItem(at: downloads)
  try fm.moveItem(at: prior, to: downloads)
  try vault.restore(record)
  let returned = try Data(contentsOf: input)
  let after = try vault.list()
  precondition(returned == example && after.records.isEmpty)
  rejected { try vault.restore(record) }
  let nested = downloads.appendingPathComponent("nested")
  try fm.createDirectory(at: nested, withIntermediateDirectories: false)
  let nestedFile = nested.appendingPathComponent("demo")
  try example.write(to: nestedFile)
  rejected { try vault.isolate(item(nestedFile), exclusions: none, since: consent) }
  let changed = try vault.isolate(item(input), exclusions: none)
  let payload = vault.directory.appendingPathComponent(changed.held)
  try Data(repeating: 65, count: example.count).write(to: payload)
  rejected { try vault.restore(changed) }
  precondition(!fm.fileExists(atPath: input.path))
  print(
    "Quarantine checks passed for identity, exclusions, consent, linked paths, collisions and restore."
  )
}
