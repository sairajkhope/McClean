import Foundation

@MainActor func remoteTests() async throws {
  let fm = FileManager.default
  let name = "CloudTest-" + UUID().uuidString
  let preferences = UserDefaults(suiteName: name)!
  defer { preferences.removePersistentDomain(forName: name) }
  let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(name)
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let old = RemoteAccount(.drive)
  let first = RemoteAccount(.drive, key: UUID(), label: "Personal")
  let second = RemoteAccount(.drive, key: UUID(), label: "Team")
  let other = RemoteAccount(.dropbox, key: first.key, label: first.label)
  for profile in [old, first, second, other] {
    try Data(profile.id.utf8).write(to: profile.file(in: root))
    preferences.set(profile.label, forKey: profile.preference)
  }
  let config = first.file(in: root)
  try Data().write(to: root.appendingPathComponent("drive-untrusted.conf"))
  let profiles = RemoteAccount.discover(.drive, in: root, defaults: preferences)
  precondition(profiles == [old, first, second])
  precondition(old.config.lastPathComponent == "drive.conf")
  precondition(!first.config.lastPathComponent.contains(first.label))
  precondition(!RemoteAccount.accepts("team", among: profiles))
  precondition(!RemoteAccount.accepts("bad\nname", among: profiles))
  precondition(RemoteAccount.accepts("旅行", among: profiles))
  precondition(first.arguments(["lsjson", "mcclean-drive:"]).contains(first.config.path))
  precondition(!first.arguments(["lsjson", "mcclean-drive:"]).contains(second.config.path))
  do {
    _ = try first.request(.dropbox, [])
    fatalError("Provider mismatch")
  } catch is ToolError {}
  let backup = config.appendingPathExtension("old")
  try fm.createSymbolicLink(at: backup, withDestinationURL: other.file(in: root))
  do {
    try first.removeCredentials(in: root, defaults: preferences)
    fatalError("Accepted credential alias")
  } catch is ToolError {}
  precondition(
    fm.fileExists(atPath: config.path) && fm.fileExists(atPath: other.file(in: root).path))
  try fm.removeItem(at: backup)
  try Data("old".utf8).write(to: backup)
  try first.removeCredentials(in: root, defaults: preferences)
  precondition(!fm.fileExists(atPath: config.path) && !fm.fileExists(atPath: backup.path))
  precondition(preferences.object(forKey: first.preference) == nil)
  precondition(RemoteAccount.discover(.drive, in: root, defaults: preferences) == [old, second])
  precondition(RemoteAccount.discover(.dropbox, in: root, defaults: preferences) == [other])

  let model = RemoteModel()
  model.select(first)
  model.rows = [RemoteFile(Name: "Report", Size: 33, ModTime: "", IsDir: false, remoteID: "id")]
  model.selection = ["id"]
  model.path = ["Team"]
  model.query = "Report"
  model.prompt = "Remove"
  model.busy = true
  model.select(second)
  precondition(model.active == first && !model.chosen.isEmpty)
  model.busy = false
  model.select(second)
  precondition(model.active == second && model.chosen.isEmpty && model.visible.isEmpty)
  precondition(model.prompt.isEmpty && model.query.isEmpty && model.path.isEmpty)

  let digest = String(repeating: "ef", count: 32)
  func record(
    _ path: String, _ id: String, size: Int = 32, key: String = "sha256", hash: String? = nil
  )
    -> [String: Any]
  {
    ["Path": path, "Size": size, "IsDir": false, "ID": id, "Hashes": [key: hash ?? digest]]
  }
  let data = try JSONSerialization.data(withJSONObject: [
    record("a/file.csv", "a"), record("b/file.csv", "b", key: "SHA-256", hash: digest.uppercased()),
    record("c/other.csv", "c", size: 34), record("d/untrusted", "d", key: "md5"),
    record("e/no-match", "e", key: "quickxor"), record("invalid", "f", hash: "0"),
    record("doubled//slash", "g"), record("a/file.csv", "h"), record("shortcut", "b"),
    record("../unsafe", "i"), record("/absolute", "j"), record("zero", "k", size: 0),
    record("bad\nname", "l"), record(String(repeating: "path/", count: 12) + "file", "m"),
    record("missing-id", ""),
  ])
  let listing = try RemoteLookup().scan(account: first, base: ["Review"], duplicates: false) {
    args in
    precondition(args.prefix(2) == ["lsjson", "mcclean-drive:Review"])
    precondition(args.contains("--recursive") && args.contains("--drive-skip-shortcuts"))
    precondition(args.contains("--max-depth") && !args.contains("--hash"))
    return data
  }
  precondition(listing.scanned == 15 && listing.skipped == 7)
  precondition(listing.hits.first?.path == "c/other.csv")
  let groups = try RemoteLookup().scan(account: first, base: [], duplicates: true) { args in
    precondition(args.contains("--hash"))
    return data
  }
  precondition(groups.groups == 1 && groups.skipped == 12 && groups.hits.count == 2)
  precondition(groups.hits.map(\.parent) == [["a"], ["b"]])
  let dropbox = try JSONSerialization.data(withJSONObject: [
    record("source", "1", key: "Dropbox"), record("copy", "2", key: "dropbox"),
    record("different algorithm", "3"), record("different size", "4", size: 1, key: "Dropbox"),
  ])
  let matches = try RemoteLookup().scan(account: other, base: [], duplicates: true) { _ in dropbox }
  precondition(matches.hits.map(\.path) == ["copy", "source"])
  let cancelled = RemoteLookup()
  cancelled.cancel()
  do {
    _ = try cancelled.scan(account: first, base: [], duplicates: true) { _ in
      fatalError("Cancelled query started")
    }
    fatalError("Ignored cancellation")
  } catch is CancellationError {}
  let bulky = Data(("[" + String(repeating: "{},", count: RemoteInventory.limit) + "{}]").utf8)
  for excessive in [bulky, Data(count: 8 * 1024 * 1024 + 1)] {
    do {
      _ = try RemoteLookup().scan(account: first, base: [], duplicates: false) { _ in excessive }
      fatalError("Oversize listing accepted")
    } catch is ToolError {}
  }
  let live = RemoteLookup()
  let sleeper = Task.detached { try live.execute("/bin/sleep", ["5"]) }
  try await Task.sleep(for: .milliseconds(100))
  live.cancel()
  do {
    _ = try await sleeper.value
    fatalError("Stopped process published results")
  } catch is CancellationError {}
  print(
    "Cloud account boundaries, recursive search, hash grouping and cancellation passed offline.")
}
