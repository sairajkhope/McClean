import AppKit

struct RestorePoint: Codable, Identifiable, Sendable, Equatable {
  let id: UUID
  let date: Date
  let path, identifier, team, version: String
  var folder: URL { Rollback.root.appendingPathComponent(id.uuidString) }
  var copy: URL { folder.appendingPathComponent("Previous.app") }
  var name: String { (path as NSString).lastPathComponent }
}

enum Rollback {
  static let root = Background.support.appendingPathComponent("Restore Points")
  static let fm = FileManager.default
  static let invalid = ToolError("Couldn’t verify the app identity or signature.")
  static func allowed(_ url: URL) -> Bool {
    url.pathExtension == "app" && url.standardizedFileURL.path == url.path
      && url.resolvingSymlinksInPath().path == url.path
      && ["/Applications", NSHomeDirectory() + "/Applications"].contains(
        url.deletingLastPathComponent().path)
  }
  static func list() -> [RestorePoint] {
    let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
    return folders.compactMap { dir -> RestorePoint? in
      guard dir.resolvingSymlinksInPath().path == dir.path,
        let data = try? Data(contentsOf: dir.appendingPathComponent("record.json")),
        let record = try? JSONDecoder().decode(RestorePoint.self, from: data),
        record.folder.path == dir.path,
        fm.fileExists(atPath: record.copy.path)
      else { return nil }
      return record
    }.sorted { $0.date > $1.date }
  }
  static func metadata(_ app: URL) throws -> Data {
    let url = app.appendingPathComponent("Contents/Info.plist")
    var info = stat()
    guard url.resolvingSymlinksInPath().path == url.path, lstat(url.path, &info) == 0,
      info.st_mode & S_IFMT == S_IFREG, info.st_size <= 4 * 1024 * 1024
    else { throw invalid }
    return try Data(contentsOf: url)
  }
  static func identity(_ app: URL) throws -> (id: String, team: String, version: String) {
    guard app.resolvingSymlinksInPath().path == app.path,
      let data = try? metadata(app),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any],
      let version = info["CFBundleShortVersionString"] as? String ?? info["CFBundleVersion"]
        as? String,
      let id = info["CFBundleIdentifier"] as? String, id.wholeMatch(of: #/[A-Za-z0-9_.-]+/#) != nil
    else { throw invalid }
    let (code, detail) = try Tool.command(
      "/usr/bin/codesign", ["-dv", app.path], includeErrors: true)
    guard code == 0,
      let match = String(decoding: detail, as: UTF8.self).firstMatch(
        of: #/(?m)^TeamIdentifier=([A-Z0-9]{10})$/#)
    else { throw invalid }
    let team = String(match.1)
    let requirement =
      "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"\(team)\""
    _ = try Tool.run(
      "/usr/bin/codesign",
      ["--verify", "--strict", "--all-architectures", "-R=" + requirement, app.path])
    return (id, team, version)
  }
  static func clone(_ source: URL, _ dest: URL) throws {
    guard
      try source.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning
        == true,
      copyfile(
        source.path, dest.path, nil,
        copyfile_flags_t(COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_EXCL | COPYFILE_NOFOLLOW))
        == 0
    else { throw ToolError("Couldn’t clone the bundle on this volume.") }
  }
  static func locked<T>(_ operation: () throws -> T) throws -> T {
    try Background.prepare(root)
    guard root.resolvingSymlinksInPath().path == root.path else { throw invalid }
    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw invalid }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      throw ToolError("Another update or restore is running.")
    }
    return try operation()
  }
  // Keep the lock through the updater so another process cannot restore mid-install.
  static func update(_ paths: [String], install: () throws -> Void) throws {
    guard !paths.isEmpty else { return try install() }
    try locked {
      guard paths.count <= 5 else { throw ToolError("Too many bundles to protect in one update.") }
      var backups = [RestorePoint]()
      for path in paths {
        let url = URL(fileURLWithPath: path)
        guard allowed(url) else { throw invalid }
        let identity = try identity(url)
        guard NSRunningApplication.runningApplications(withBundleIdentifier: identity.id).isEmpty
        else { throw ToolError("Quit the app first.") }
        let point = RestorePoint(
          id: UUID(), date: Date(), path: path, identifier: identity.id, team: identity.team,
          version: identity.version)
        try fm.createDirectory(
          at: point.folder, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700])
        do {
          try clone(url, point.copy)
          guard try Self.identity(point.copy) == identity else { throw invalid }
          try JSONEncoder().encode(point).write(
            to: point.folder.appendingPathComponent("record.json"), options: .atomic)
          backups.append(point)
        } catch {
          try? fm.removeItem(at: point.folder)
          throw error
        }
      }
      // Limit retention to five McClean-created, validated restore point directories.
      for old in list().dropFirst(5) {
        // A failed Trash operation may have left the user's displaced app here.
        guard
          (try? fm.contentsOfDirectory(atPath: old.folder.path).sorted()) == [
            "Previous.app", "record.json",
          ],
          let checked = try? identity(old.copy),
          checked == (old.identifier, old.team, old.version),
          !NSWorkspace.shared.runningApplications.contains(where: {
            $0.bundleURL?.path == old.copy.path
          })
        else { continue }
        try? fm.removeItem(at: old.folder)
      }
      // Recheck after cloning. An app may have reopened or updated itself meanwhile.
      for point in backups {
        guard
          NSRunningApplication.runningApplications(withBundleIdentifier: point.identifier).isEmpty,
          try identity(URL(fileURLWithPath: point.path)) == (
            point.identifier, point.team, point.version
          )
        else { throw ToolError("The app reopened or changed. Quit it and check again.") }
      }
      try install()
      for point in backups {
        guard let current = try? identity(URL(fileURLWithPath: point.path)),
          current.id == point.identifier, current.team == point.team
        else { throw ToolError("Couldn’t verify the updated app. Review its restore point.") }
      }
    }
  }
  static func exchange(_ copy: URL, _ target: URL, existing: Bool) throws {
    let mode = existing ? RENAME_SWAP : RENAME_EXCL
    guard renamex_np(copy.path, target.path, UInt32(mode | RENAME_NOFOLLOW_ANY)) == 0 else {
      throw ToolError(
        "Restore failed. Check folder permissions and that the app is on the same volume.")
    }
  }
  static func restore(_ point: RestorePoint) throws -> String {
    try locked {
      let target = URL(fileURLWithPath: point.path)
      guard allowed(target), list().contains(point),
        NSRunningApplication.runningApplications(withBundleIdentifier: point.identifier).isEmpty
      else {
        throw ToolError("Quit the app and check the original location.")
      }
      let backup = try identity(point.copy)
      guard backup == (point.identifier, point.team, point.version) else { throw invalid }
      let exists = fm.fileExists(atPath: target.path)
      if exists {
        let current = try identity(target)
        guard current.id == backup.id, current.team == backup.team else { throw invalid }
      }
      let temp = point.folder.appendingPathComponent(UUID().uuidString + ".app")
      var swapped = false
      defer { if !swapped && fm.fileExists(atPath: temp.path) { try? fm.removeItem(at: temp) } }
      try clone(point.copy, temp)
      guard try identity(temp) == backup else { throw invalid }
      try exchange(temp, target, existing: exists)
      swapped = true
      if exists {
        do { try fm.trashItem(at: temp, resultingItemURL: nil) } catch {
          return "Restored. The displaced app remains at \(temp.path)."
        }
      }
      return "Restored \(point.name) \(point.version). Review automatic updates before reopening."
    }
  }
}
