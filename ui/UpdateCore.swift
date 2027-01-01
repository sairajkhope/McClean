import AppKit

struct ToolError: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

enum Tool {
  static func run(_ path: String, _ args: [String], brew: Bool = false, timeout: TimeInterval = 0)
    throws -> Data
  {
    let (code, data) = try command(path, args, brew: brew, timeout: timeout)
    guard code == 0 else {
      throw ToolError(
        "\(URL(fileURLWithPath:path).lastPathComponent) failed (\(code)). Check permissions and network access."
      )
    }
    return data
  }
  static func command(
    _ path: String, _ args: [String], brew: Bool = false, timeout: TimeInterval = 0,
    includeErrors: Bool = false
  ) throws -> (Int32, Data) {
    let process = Process()
    let stream = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.standardOutput = stream
    process.standardError = includeErrors ? stream : FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    process.qualityOfService = .utility
    process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    if brew {
      let bin = URL(fileURLWithPath: path).deletingLastPathComponent().path
      process.environment = [
        "HOME": NSHomeDirectory(), "USER": NSUserName(),
        "PATH": bin + ":/usr/bin:/bin:/usr/sbin:/sbin",
        "LANG": "en_US.UTF-8", "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1",
        "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_ENV_HINTS": "1", "NONINTERACTIVE": "1",
        "SUDO_ASKPASS": "/usr/bin/false", "GIT_TERMINAL_PROMPT": "0",
        "GIT_ASKPASS": "/usr/bin/false", "SSH_ASKPASS": "/usr/bin/false",
        "npm_config_update_notifier": "false",
      ]
      if args.first == "upgrade" {
        // Do not implicitly upgrade unselected reverse dependents.
        process.environment?["HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"] = "1"
      }
      // Keep npm's temporary object nursery small during registry reads only.
      if bin + "/npm" == path, args.first == "outdated" {
        process.environment?["NODE_OPTIONS"] = "--max-semi-space-size=2"
      }
    }
    try process.run()
    if timeout > 0 {
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak process] in
        if let process, process.isRunning { process.terminate() }
      }
    }
    var data = Data()
    do {
      while let chunk = try stream.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
        guard data.count + chunk.count <= 16 * 1024 * 1024 else {
          throw ToolError("Command output exceeds 16 MiB. Try a smaller request.")
        }
        data.append(chunk)
      }
    } catch {
      try? stream.fileHandleForReading.close()
      if process.isRunning { process.terminate() }
      process.waitUntilExit()
      throw error
    }
    process.waitUntilExit()
    return (process.terminationStatus, data)
  }
}

struct Cask: Decodable, Identifiable, Sendable {
  let name: String
  let installedVersions: [String]
  let currentVersion: String
  let pinned: Bool?
  enum CodingKeys: String, CodingKey {
    case name, pinned
    case installedVersions = "installed_versions"
    case currentVersion = "current_version"
  }
  var id: String { name }
  var valid: Bool {
    pinned != true && name.range(of: "^[a-z0-9][a-z0-9@+._-]*$", options: .regularExpression) != nil
      && !name.contains("..") && !name.contains("\n") && !name.contains("\r")
  }
}
enum Updates {
  struct Outdated: Decodable {
    let casks: [Cask]
    let formulae: [Cask]?
  }
  static let prefixes = ["/opt/homebrew", "/usr/local"]

  static func trustedExecutable(_ path: String, prefix: String) -> Bool {
    guard let real = Background.physicalPath(URL(fileURLWithPath: path)),
      real.hasPrefix(prefix + "/"), access(real, X_OK) == 0
    else { return false }
    var current = real
    while true {
      var info = stat()
      guard lstat(current, &info) == 0,
        info.st_uid == 0 || info.st_uid == geteuid(), info.st_mode & 0o002 == 0,
        info.st_mode & S_IFMT == (current == real ? S_IFREG : S_IFDIR)
      else { return false }
      if current == "/" { return true }
      current = (current as NSString).deletingLastPathComponent
    }
  }
  static func manager(_ name: String) -> String? {
    for prefix in prefixes {
      let bin = prefix + "/bin/"
      guard trustedExecutable(bin + name, prefix: prefix),
        name != "npm" || trustedExecutable(bin + "node", prefix: prefix)
      else { continue }
      return bin + name
    }
    return nil
  }
  static var brew: String? { manager("brew") }
  static func parse(_ data: Data) throws -> [Cask] {
    try JSONDecoder().decode(Outdated.self, from: data).casks.filter(\.valid)
  }
  static func check() throws -> [Cask] {
    guard let brew else {
      throw ToolError("Homebrew was not found. Install Homebrew to manage casks.")
    }
    return try parse(Tool.run(brew, ["outdated", "--cask", "--json=v2"], brew: true))
  }

  // Automatic installs accept only checksum-pinned, ordinary .app casks from the official tap.
  static func automaticTargets(_ data: Data, name: String) throws -> [String] {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let casks = root["casks"] as? [[String: Any]], casks.count == 1, let c = casks.first,
      c["token"] as? String == name, c["tap"] as? String == "homebrew/cask",
      let sha = c["sha256"] as? String, sha.wholeMatch(of: #/[a-fA-F0-9]{64}/#) != nil,
      let artifacts = c["artifacts"] as? [[String: Any]]
    else { return [] }
    var paths = [String]()
    for artifact in artifacts {
      if artifact.keys.allSatisfy({ $0 == "zap" }) { continue }
      guard artifact.keys.allSatisfy({ $0 == "app" || $0 == "target" }),
        let args = artifact["app"] as? [String], args.count == 1, let file = args.first,
        file.hasSuffix(".app"), !file.hasPrefix("."), !file.contains("/"),
        file.rangeOfCharacter(from: .controlCharacters) == nil
      else { return [] }
      let path = artifact["target"] as? String ?? "/Applications/" + file
      guard path == "/Applications/" + file else { return [] }
      paths.append(path)
    }
    return Set(paths).count == paths.count ? paths : []
  }
  static func install(
    _ apps: [Cask], automatic: Bool,
    run: @escaping (String, [String]) throws -> Data = { try Tool.run($0, $1, brew: true) },
    executable: String? = brew,
    protect: ([String], () throws -> Void) throws -> Void,
    running: Set<String> = Set(
      NSWorkspace.shared.runningApplications.compactMap { $0.bundleURL?.path })
  ) -> String {
    guard let executable else { return "Homebrew is unavailable." }
    var log = [String]()
    for app in apps where app.valid {
      do {
        let data = try run(executable, ["info", "--json=v2", "--cask", app.name])
        let targets = try automaticTargets(data, name: app.name)
        if automatic && targets.isEmpty {
          log.append("\(app.name) · manual review required")
          continue
        }
        if targets.contains(where: running.contains) {
          log.append("\(app.name) · quit the app first")
          continue
        }
        try protect(targets) { _ = try run(executable, ["upgrade", "--cask", app.name]) }
        if targets.isEmpty { log.append("\(app.name) · no compatible restore point") }
        log.append("\(app.name) · update command completed")
      } catch { log.append("\(app.name) · \(error.localizedDescription)") }
    }
    return log.isEmpty ? "No eligible updates found." : log.joined(separator: "\n")
  }
}

enum DailyJob {
  static let label = "org.mcclean.daily-updates"
  static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/LaunchAgents")
  static let file = dir.appendingPathComponent(label + ".plist")
  static let record = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/McClean/last-update.txt")
  static var domain: String { "gui/\(getuid())" }
  static var enabled: Bool { FileManager.default.fileExists(atPath: file.path) }
  static let hours = (12...23).map { ["Hour": $0, "Minute": 0] }
  static func matches(_ plist: [String: Any], executable: String) -> Bool {
    plist["Label"] as? String == label
      && plist["ProgramArguments"] as? [String] == [executable]
      && plist["StartCalendarInterval"] as? [[String: Int]] == hours
  }
  static var authorized: Bool {
    guard let executable = Bundle.main.executableURL, geteuid() != 0,
      Background.physicalPath(file) == file.path,
      let plist = NSDictionary(contentsOf: file) as? [String: Any]
    else { return false }
    return matches(plist, executable: executable.path)
  }
  static var needsMigration: Bool {
    guard let plist = NSDictionary(contentsOf: file) as? [String: Any],
      let helper = Bundle.main.url(forAuxiliaryExecutable: "daily-updates")
    else { return true }
    return !matches(plist, executable: helper.path)
  }
  static func configuration(_ helper: String) throws -> Data {
    try PropertyListSerialization.data(
      fromPropertyList: [
        "Label": label, "ProgramArguments": [helper], "ProcessType": "Background",
        "StartCalendarInterval": hours,
      ], format: .xml, options: 0)
  }
  static func configure(enable: Bool) throws {
    try Background.configure(
      label, "daily-updates", enable: enable,
      settings: ["StartCalendarInterval": hours])
  }
}
