import Foundation

@MainActor func deepTests() async throws {
  typealias Inventory = DeepInventory
  let fm = FileManager.default
  let root = URL(fileURLWithPath: fm.currentDirectoryPath)
    .appendingPathComponent("build/deep-" + UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  func write(_ path: String) throws {
    let url = root.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("Sample".utf8).write(to: url)
  }

  let missing = "org.example.Absent"
  for name in [
    missing, "org.example.Registered", "com.apple.system", "org.example.Open",
    "org.example.Installed", "org.example.Installed.Helper", "org.example.Indexed",
    "org.mcclean.desktop", "org..invalid",
  ] {
    try write("Library/Caches/" + name + "/cache")
    try write("Library/Preferences/" + name + ".plist")
  }
  try write("Library/Application Support/" + missing + "/state")
  try write("Library/Caches/org.example.One/cache")
  try write("Library/Application Support/Code/GPUCache/file")
  try write("Library/Application Support/Code/User/settings")
  try write("Library/Mail Downloads/Attachment.pdf")
  try write(".Trash/Discard.txt")
  try fm.createSymbolicLink(
    at: root.appendingPathComponent("Library/Application Support/Code/Cache"),
    withDestinationURL: root.appendingPathComponent("Library/Application Support/Code/User"))

  let plan = try Inventory.discover(
    .leftovers, at: root,
    known: ["org.example.open", "org.example.installed"], indexed: ["org.example.indexed"],
    registered: { $0 == "org.example.Registered" })
  precondition(plan.locations.count == 3)
  precondition(plan.locations.allSatisfy { $0.owner == missing })
  precondition(!Inventory.associated("org.example.Apple", with: ["org.example.app"]))
  let index = Inventory.AppIndex(["COM.EXAMPLE.Client", "net.other.app.helper"])
  precondition(index.contains("com.example.client.Agent") && index.contains("net.other.app"))
  precondition(!index.contains("com.example.client2") && !index.contains("net.other.ap"))
  precondition(Inventory.hasEvidence(for: missing, at: root))
  precondition(!Inventory.hasEvidence(for: "org.example.One", at: root))
  let absent = try Inventory.discover(.leftovers, at: root, indexed: nil)
  precondition(absent.missingIndex)
  let caches = try Inventory.discover(.caches, at: root)
  precondition(
    caches.locations.count == 1 && caches.locations[0].url.lastPathComponent == "GPUCache")
  let mail = try Inventory.discover(.mail, at: root)
  let trash = try Inventory.discover(.trash, at: root)
  precondition(mail.locations.count == 1 && trash.locations.count == 1)

  // Use a fixture HOME even when CI extracts the checkout outside the user's home.
  let batch = plan.locations + caches.locations + mail.locations + trash.locations
  let process = Process()
  process.executableURL = Bundle.main.url(forAuxiliaryExecutable: "scanner")
  process.arguments = ["measure-paths"]
  process.environment = ["HOME": root.path]
  let input = Pipe()
  let output = Pipe()
  process.standardInput = input
  process.standardOutput = output
  try process.run()
  try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(batch.map(\.request)))
  try input.fileHandleForWriting.close()
  let result = try JSONDecoder().decode(
    Report.self,
    from: output.fileHandleForReading.readDataToEndOfFile())
  process.waitUntilExit()
  precondition(process.terminationStatus == 0 && result.items.count == batch.count)
  let rows = try batch.map { path -> Inventory.Row in
    guard let item = result.items.first(where: { $0.path == path.url.path }) else {
      throw ToolError("Missing deep cleanup fixture")
    }
    return Inventory.Row(location: path, item: item)
  }
  func allowed(
    _ row: Inventory.Row, _ exclusions: [String] = [],
    running: Set<String> = [], missingIndex: Bool = false
  ) -> Bool {
    Inventory.eligible(
      row, at: root, exclusions: CleanupExclusions(exclusions),
      running: running, missingIndex: missingIndex)
  }
  let choices = rows.filter { allowed($0) }
  precondition(choices.count == 2)
  let cache = choices.first { $0.location.kind == .cache }!
  let app = choices.first { $0.location.kind == .appCache }!
  precondition(!allowed(cache, missingIndex: true))
  precondition(!allowed(cache, [cache.id + "/cache"]))
  precondition(!allowed(cache, running: [missing.lowercased()]))
  precondition(!allowed(app, running: ["com.microsoft.vscode.helper"]))
  precondition(!allowed(app, [root.path]))
  try write("Library/Caches/" + missing + "/new")
  do {
    _ = try Model.move([cache.item], keeping: []) { _ in fatalError("Moved changed data") }
    fatalError("Accepted changed cache")
  } catch is ScanError {}
  print("Deep cleanup checks passed for matching, exclusions, permissions and changed caches.")
}
