import Foundation

enum Background {
  static let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/McClean")
  static let agentDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/LaunchAgents")
  static let guardLabel = "org.mcclean.file-monitor"
  static let guardState = support.appendingPathComponent("monitor.json")
  static let alerts = support.appendingPathComponent("alerts.json")
  static var domain: String { "gui/\(getuid())" }
  static func file(_ label: String) -> URL { agentDir.appendingPathComponent(label + ".plist") }
  static func enabled(_ label: String) -> Bool {
    FileManager.default.fileExists(atPath: file(label).path)
  }
  // Foundation can shorten /private/var to /var even when the latter is a link.
  // Use the physical spelling for both root selection and no-link checks.
  static func physicalPath(_ url: URL) -> String? {
    guard url.isFileURL, let resolved = realpath(url.path, nil) else { return nil }
    defer { free(resolved) }
    return String(validatingCString: resolved)
  }

  // Restrict state and OAuth files via the opened descriptor, never a link target.
  static func secure(_ url: URL, directory: Bool = false, allowMissing: Bool = false) throws {
    let invalid = ToolError("Unsafe Lightning McClean storage path or permissions.")
    let parent = url.deletingLastPathComponent()
    // Use lexical normalization here. standardizedFileURL also rewrites existing paths.
    guard url.isFileURL, !url.path.utf8.contains(0), url.standardized.path == url.path,
      !url.lastPathComponent.isEmpty, url.path != "/", physicalPath(parent) == parent.path
    else { throw invalid }
    var info = stat()
    if lstat(url.path, &info) != 0 {
      if allowMissing && errno == ENOENT { return }
      throw invalid
    }
    let kind = directory ? S_IFDIR : S_IFREG
    guard info.st_mode & S_IFMT == kind else { throw invalid }
    let fd = open(
      url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (directory ? O_DIRECTORY : 0))
    guard fd >= 0 else { throw invalid }
    defer { close(fd) }
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == kind, info.st_uid == getuid(),
      directory || info.st_nlink == 1
    else { throw invalid }
    let mode: mode_t = directory ? 0o700 : 0o600
    if info.st_mode & 0o7777 != mode, fchmod(fd, mode) != 0 { throw invalid }
  }
  static func prepare(_ dir: URL = support) throws {
    if dir != support { try prepare() }
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try secure(dir, directory: true)
  }
  static func store(_ data: Data, at url: URL) throws {
    try prepare()
    guard url.deletingLastPathComponent().path == support.path else {
      throw ToolError("Invalid destination.")
    }
    try secure(url, allowMissing: true)
    try data.write(to: url, options: .atomic)
    try secure(url)
  }
  static func configure(
    _ label: String, _ helper: String, enable: Bool, settings: [String: Any],
    arguments: [String] = []
  )
    throws
  {
    let path = file(label)
    if enable {
      guard let url = Bundle.main.url(forAuxiliaryExecutable: helper), !enabled(label) else {
        throw ToolError("Missing helper or existing schedule.")
      }
      var info = settings
      info["Label"] = label
      info["ProgramArguments"] = [url.path] + arguments
      info["ProcessType"] = "Background"
      let data = try PropertyListSerialization.data(
        fromPropertyList: info, format: .xml, options: 0)
      try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
      try data.write(to: path, options: .withoutOverwriting)
      do { _ = try Tool.run("/bin/launchctl", ["bootstrap", domain, path.path]) } catch {
        try? FileManager.default.removeItem(at: path)
        throw error
      }
    } else if enabled(label) {
      let key = domain + "/" + label
      if (try? Tool.run("/bin/launchctl", ["print", key])) != nil {
        _ = try Tool.run("/bin/launchctl", ["bootout", key])
      }
      guard unlink(path.path) == 0 else { throw ToolError("Could not remove schedule.") }
    }
  }
}
struct GuardStatus: Codable {
  var expanded: Bool? = nil
  var scanned = 0, skipped = 0, dropped = 0, errors = 0
  var last = Date()
}
struct Finding: Codable, Identifiable {
  let path: String
  let kind: String
  var id: String { path }
}
