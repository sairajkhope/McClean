import Foundation

@MainActor func growthTests() async throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  guard let path = Background.physicalPath(root) else { fatalError("Cannot resolve test folder") }
  let folder = URL(fileURLWithPath: path, isDirectory: true)
  let store = GrowthRules(history: folder.appendingPathComponent("fixture.json"))
  let child = folder.appendingPathComponent("Project", isDirectory: true)
  try fm.createDirectory(at: child, withIntermediateDirectories: false)
  let file = child.appendingPathComponent("test")
  let payload = Data("Fixture".utf8)
  try payload.write(to: file)
  let mb: Int64 = 1_000_000
  func snapshot(
    _ sizes: [String: Int64], root: String = "", omitted: Int = 0, skipped: Int = 0,
    other: Int64 = 0
  ) -> StorageSnapshot {
    StorageSnapshot(
      id: UUID(), date: Date(), root: root.isEmpty ? path : root, free: nil,
      summary: .init(entries: sizes, other: other, omitted: omitted, skipped: skipped, visited: 20))
  }
  let first = snapshot(["Project": 10 * mb, "Old": 800 * mb])
  let second = snapshot(["Project": 110 * mb, "Second": 300 * mb])
  let foreign = snapshot(["Project": 1500 * mb], root: "/different")
  let third = snapshot(["Project": 240 * mb, "Second": 390 * mb])
  let fourth = snapshot(["Project": 400 * mb, "Second": 390 * mb])
  var rule = GrowthRule(root: path, thresholdMB: 100)
  precondition(rule.valid && !GrowthRule(root: "relative").valid)
  precondition(rule.destination("../outside") == nil)
  precondition(rule.destination("One/Two") == nil)
  precondition(rule.currentDirectory(rule.destination("Project")!))
  let alias = folder.appendingPathComponent("Alias")
  try fm.createSymbolicLink(at: alias, withDestinationURL: child)
  precondition(!rule.currentDirectory(alias))
  try History.save(first, at: store.history)
  precondition(!fm.fileExists(atPath: store.file.path))
  var rules = try store.apply(.save(rule))
  precondition(rules.count == 1 && rules[0].event == nil)
  try History.save(second, at: store.history)
  rules = try store.load()
  precondition(rules[0].event == nil)
  rule.individual = true
  rule.contains = "PROJ"
  rule.review = .developer
  rules = try store.apply(.save(rule))
  precondition(rules[0].event?.change == 100 * mb && rules[0].tool == .developer)
  precondition(rules[0].candidates(from: first, to: second).map(\.name) == ["Project"])
  rules = try store.apply(.dismiss(path, second.id, true))
  precondition(rules[0].event?.dismissed == true)
  rules = try store.apply(.dismiss(path, second.id, false))
  precondition(rules[0].event?.dismissed == false)
  try History.save(foreign, at: store.history)
  try History.save(third, at: store.history)
  rules = try store.load()
  precondition(rules[0].event?.change == 130 * mb && rules[0].event?.before == second.id)
  do {
    try store.apply(.dismiss(path, second.id, true))
    fatalError("Dismissed a newer alert with a stale identifier")
  } catch is ToolError {}
  rule.individual = false
  rules = try store.apply(.save(rule))
  precondition(rules[0].event?.change == 220 * mb)
  precondition(rules[0].candidates(from: second, to: third).count == 2)
  rule.enabled = false
  rules = try store.apply(.save(rule))
  precondition(rules[0].event == nil)
  rule.enabled = true
  try store.apply(.save(rule))
  try History.save(fourth, at: store.history)
  rules = try store.load()
  precondition(rules[0].event?.change == 160 * mb)
  try History.save(snapshot(["Project": 1200 * mb], skipped: 1), at: store.history)
  rules = try store.load()
  precondition(rules[0].event == nil)
  rule.individual = true
  rule.contains = ""
  let omitted = snapshot(["New": 3000 * mb], omitted: 1)
  precondition(rule.candidates(from: fourth, to: omitted).isEmpty)
  let invalid = snapshot(["../bad": 8000 * mb, "a/b": 3000 * mb])
  precondition(rule.candidates(from: fourth, to: invalid).isEmpty)
  try History.save(nil, at: store.history)
  rules = try store.load()
  precondition(rules.count == 1 && rules[0].event == nil)
  rules = try store.apply(.remove(path))
  precondition(rules.isEmpty)
  var limitRule = GrowthRule(root: path, thresholdMB: 100)
  try store.apply(.save(limitRule))
  try History.save(first, at: store.history)
  try History.save(third, at: store.history)
  try History.save(fourth, at: store.history)
  rules = try store.load()
  precondition(rules[0].event != nil)
  for _ in 0..<29 { try History.save(foreign, at: store.history) }
  rules = try store.load()
  precondition(rules[0].event == nil)
  limitRule.thresholdMB = 0
  do {
    try store.apply(.save(limitRule))
    fatalError("Accepted an invalid threshold")
  } catch is ToolError {}
  for i in 1..<GrowthRules.capacity {
    try store.apply(.save(GrowthRule(root: "/Sample-\(i)")))
  }
  do {
    try store.apply(.save(GrowthRule(root: "/OverLimit")))
    fatalError("Accepted too many rules")
  } catch is ToolError {}
  let actual = try Data(contentsOf: file)
  precondition(actual == payload)
  try fm.removeItem(at: store.file)
  try fm.createSymbolicLink(at: store.file, withDestinationURL: file)
  do {
    try store.apply(.save(rule))
    fatalError("Saved through a linked rules file")
  } catch is ToolError {}
  do {
    try History.save(first, at: store.history)
    fatalError("Missing alert warning")
  } catch let failure as History.AlertSaveFailure {
    precondition(failure.snapshots.last?.id == first.id)
  }
  let unchanged = try Data(contentsOf: file)
  precondition(unchanged == payload)
  print("Growth rules passed threshold, scope, review, dismissal, persistence and link checks.")
}
