import AppKit

enum Source: String, CaseIterable, Codable, Sendable {
  case cask = "Casks"
  case formula = "Formulae"
  case npm = "npm"
  case sparkle = "Standalone"
}
struct Change: Identifiable, Sendable, Equatable {
  let source: Source
  let name: String
  let current: String
  let latest: String
  var path: String?
  var id: String { source.rawValue + "|" + (path ?? name) }
  var asCask: Cask {
    Cask(name: name, installedVersions: [current], currentVersion: latest, pinned: false)
  }
}
struct UpdatePolicy: Codable, Sendable {
  var install = Set<Source>()
  var refreshBrew = false
  // Older versions could decode .npm in install but never acted on it.
  // Require an additional explicit consent flag before it can take effect.
  var npmPatches: Bool?
  var quietOnly: Bool?
  var quiet: Bool { quietOnly ?? true }
  var excluded = Set<String>()
  static let url = Background.support.appendingPathComponent("policy.json")
  static func load() -> Self {
    guard (try? Background.secure(url)) != nil else { return Self() }
    return (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url))) ?? Self()
  }
  func save() throws { try Background.store(JSONEncoder().encode(self), at: Self.url) }
  var activeSources: Set<Source> { npmPatches == true ? install : install.subtracting([.npm]) }
  mutating func setAutomatic(_ source: Source, enabled: Bool) {
    if source == .npm { npmPatches = enabled }
    if enabled { install.insert(source) } else { install.remove(source) }
  }
  func allows(_ change: Change) -> Bool {
    activeSources.contains(change.source) && !excluded.contains(change.id)
      && (change.source != .npm || Maintenance.npmPatch(change))
  }
}

enum Maintenance {
  static var npm: String? { Updates.manager("npm") }
  static var standalone: String {
    Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Helpers/Standalone.app/Contents/MacOS/standalone").path
  }
  static func parseBrew(_ data: Data) throws -> [Change] {
    let parsed = try JSONDecoder().decode(Updates.Outdated.self, from: data)
    var results = [Change]()
    for (source, items) in [(Source.cask, parsed.casks), (.formula, parsed.formulae ?? [])] {
      results += items.filter(\.valid).map {
        Change(
          source: source, name: $0.name, current: $0.installedVersions.joined(separator: ", "),
          latest: $0.currentVersion)
      }
    }
    return results
  }
  static func stableVersion(_ text: String) -> [UInt32]? {
    let fields = text.split(separator: ".", omittingEmptySubsequences: false)
    guard fields.count == 3,
      fields.allSatisfy({
        !$0.isEmpty && ($0 == "0" || !$0.hasPrefix("0"))
          && $0.utf8.allSatisfy { (48...57).contains($0) }
      })
    else { return nil }
    let values = fields.compactMap { UInt32($0) }
    return values.count == 3 ? values : nil
  }
  static func npmSpec(_ name: String, _ version: String) -> String? {
    guard name.utf8.count <= 214, !name.contains(".."),
      name.wholeMatch(of: #/(@[a-z0-9][a-z0-9._-]*\/)?[a-z0-9][a-z0-9._-]*/#) != nil,
      stableVersion(version) != nil,
      !["npm", "corepack", "node", "node_modules", "favicon.ico"].contains(name)
    else { return nil }
    return name + "@" + version
  }
  static func npmPatch(_ change: Change) -> Bool {
    guard change.source == .npm, change.path == nil,
      npmSpec(change.name, change.latest) != nil,
      let before = stableVersion(change.current), let after = stableVersion(change.latest)
    else { return false }
    return before.prefix(2) == after.prefix(2) && after[2] > before[2]
  }
  static func parseNPM(_ data: Data) throws -> [Change] {
    struct Version: Decodable {
      let current: String?
      let wanted: String?
    }
    let values = try JSONDecoder().decode([String: Version].self, from: data)
    return values.compactMap { key, v in
      guard let current = v.current, let wanted = v.wanted,
        let from = stableVersion(current), let to = stableVersion(wanted),
        from.lexicographicallyPrecedes(to),
        npmSpec(key, wanted) != nil
      else { return nil }
      return Change(source: .npm, name: key, current: current, latest: wanted)
    }
  }
  static func managedPaths(_ data: Data) throws -> Set<String> {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let apps = root["casks"] as? [[String: Any]]
    else { throw ToolError("No cask inventory") }
    var managed = Set<String>()
    for c in apps {
      for artifact in c["artifacts"] as? [[String: Any]] ?? [] {
        if let target = artifact["target"] as? String { managed.insert(target) }
        if let path = (artifact["app"] as? [Any])?.first as? String {
          managed.insert("/Applications/" + (path as NSString).lastPathComponent)
        }
      }
    }
    return managed
  }
  static func candidate(_ url: URL) -> Change? {
    let roots = ["/Applications", NSHomeDirectory() + "/Applications"]
    guard roots.contains(url.deletingLastPathComponent().path), url.pathExtension == "app",
      url.resolvingSymlinksInPath().path == url.path,
      !FileManager.default.fileExists(atPath: url.path + "/Contents/_MASReceipt/receipt"),
      let raw = try? Rollback.metadata(url),
      let plist = try? PropertyListSerialization.propertyList(from: raw, format: nil)
        as? [String: Any],
      let feed = plist["SUFeedURL"] as? String, let u = URL(string: feed), u.scheme == "https",
      u.host != nil, u.user == nil, u.password == nil,
      let key = plist["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
      let version = plist["CFBundleShortVersionString"] as? String,
      !version.isEmpty, version.utf8.count <= 128, !version.contains("/"),
      version.rangeOfCharacter(from: .controlCharacters) == nil,
      url.lastPathComponent.rangeOfCharacter(from: .controlCharacters) == nil,
      (try? Tool.run(
        "/usr/bin/codesign", ["--verify", "--strict", "-R=anchor apple generic", url.path],
        timeout: 60)) != nil
    else { return nil }
    return Change(
      source: .sparkle, name: url.deletingPathExtension().lastPathComponent, current: version,
      latest: "Signed update", path: url.path)
  }
  static func probe(_ path: String) throws -> Int32 {
    try Tool.command(
      standalone, [path, "--probe", "--user-agent-name", "Lightning McClean"], timeout: 35
    ).0
  }
  static func caskInventory() throws -> Set<String> {
    guard let brew = Updates.brew else {
      guard
        !Updates.prefixes.contains(where: {
          FileManager.default.fileExists(atPath: $0 + "/bin/brew")
        })
      else { throw review }
      return []
    }
    return try managedPaths(
      Tool.run(brew, ["info", "--cask", "--installed", "--json=v2"], brew: true, timeout: 90))
  }

  struct StandaloneReport {
    var checked = 0, failed = 0
    var changes = [Change]()
    func json() throws -> Data {
      // Use an allowlist rather than serializing Change, which contains the local path.
      let items = changes.map { ["name": $0.name, "current": $0.current, "latest": $0.latest] }
      return try JSONSerialization.data(
        withJSONObject: [
          "checked": checked, "failed": failed, "items": items,
        ], options: .sortedKeys)
    }
  }
  static func checkStandalone(managed: Set<String>) -> StandaloneReport {
    var report = StandaloneReport()
    for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
      let urls =
        (try? FileManager.default.contentsOfDirectory(
          at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
          options: .skipsHiddenFiles)) ?? []
      for url in urls where !managed.contains(url.path) {
        if Task.isCancelled { return report }
        guard let c = candidate(url), !Task.isCancelled else { continue }
        report.checked += 1
        switch try? probe(url.path) {
        case 0: report.changes.append(c)
        case 4: break
        default: report.failed += 1
        }
      }
    }
    report.changes.sort { $0.id < $1.id }
    return report
  }

  static func check() -> ([Change], String) {
    var results = [Change]()
    var notes = [String]()
    if Task.isCancelled { return ([], "") }
    if let brew = Updates.brew {
      do {
        results += try parseBrew(
          Tool.run(brew, ["outdated", "--json=v2"], brew: true, timeout: 90))
      } catch { notes.append("Homebrew check failed.") }
    } else {
      notes.append("Homebrew unavailable.")
    }
    if Task.isCancelled { return ([], "") }
    if let npm {
      do {
        let (code, data) = try Tool.command(
          npm,
          [
            "outdated", "--global", "--json", "--ignore-scripts", "--fetch-retries=1",
            "--maxsockets=2",
          ], brew: true, timeout: 90)
        guard [0, 1].contains(code),
          let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          obj["error"] == nil
        else { throw ToolError("npm unavailable") }
        results += try parseNPM(data)
      } catch { notes.append("Global npm check failed.") }
    } else {
      notes.append("Global npm unavailable.")
    }
    if Task.isCancelled { return ([], "") }
    do {
      let report = try checkStandalone(managed: caskInventory())
      results += report.changes
      notes.append("\(report.checked) signed feeds checked · \(report.failed) need review")
    } catch { notes.append("Could not distinguish casks from standalone apps.") }
    return (results.sorted { $0.id < $1.id }, notes.joined(separator: " "))
  }
  typealias Command = (String, [String]) throws -> Data
  static let stale = ToolError("Version, source or eligibility changed. Check again.")
  static let review = ToolError("Needs manual review.")
  static let unconfirmed = ToolError(
    "Couldn’t confirm the new version. Check again before retrying.")

  // Lock the same directory descriptor in the GUI and scheduled helper. The descriptor is
  // close-on-exec and the kernel releases the lock even if the helper is interrupted.
  static func exclusive<T>(_ operation: () throws -> T) throws -> T {
    try Background.prepare()
    let fd = open(Background.support.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw ToolError("Couldn’t open update storage.") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      throw ToolError("Maintenance is already running. Try again when it finishes.")
    }
    return try operation()
  }

  static func packageCommand(_ tool: String, _ args: [String]) throws -> Data {
    let installing = ["upgrade", "install"].contains(args.first ?? "")
    let (status, data) = try Tool.command(tool, args, brew: true, timeout: installing ? 900 : 90)
    return try packageResponse(args, status: status, data: data)
  }
  static func packageResponse(_ args: [String], status: Int32, data: Data) throws -> Data {
    if status == 0 { return data }
    // Homebrew signals an outdated *named* package with exit 1. Accept only a matching
    // parsed offer here. installBrew also compares both versions immediately before upgrade.
    guard status == 1, args.count == 4, args[0] == "outdated", args[1] == "--json=v2",
      args[2] == "--formula" || args[2] == "--cask",
      let offers = try? parseBrew(data), offers.count == 1, let offer = offers.first,
      offer.name == args[3], offer.source == (args[2] == "--formula" ? .formula : .cask)
    else {
      throw ToolError("Package command failed (\(status)). Recheck permissions and network access.")
    }
    return data
  }
  static func registryTarball(_ name: String, version: String) -> String {
    "https://registry.npmjs.org/\(name)/-/\((name as NSString).lastPathComponent)-\(version).tgz"
  }
  static func repository(_ metadata: [String: Any]) -> String? {
    guard let repository = metadata["repository"] as? [String: Any],
      let url = repository["url"] as? String,
      url.hasPrefix("git+https://") || url.hasPrefix("https://")
    else { return nil }
    return url
  }
  static func installedNPM(
    _ data: Data, name: String, version: String, repositoryURL: String?, automatic: Bool
  )
    throws -> Bool
  {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      root["error"] == nil,
      let dependencies = root["dependencies"] as? [String: [String: Any]],
      let entry = dependencies[name], entry["name"] as? String == name,
      entry["version"] as? String == version,
      entry["link"] as? Bool != true, entry["private"] as? Bool != true,
      entry["overridden"] as? Bool != true, entry["problems"] == nil,
      entry["missing"] == nil, entry["invalid"] == nil,
      let path = entry["path"] as? String, path.hasSuffix("/node_modules/" + name),
      Background.physicalPath(URL(fileURLWithPath: path)) == path
    else { return false }
    if !automatic { return true }
    if entry["resolved"] != nil {
      return entry["resolved"] as? String == registryTarball(name, version: version)
    }
    // Modern global installations often omit _resolved and have no lockfile.
    // Require a matching HTTPS repository in both manifests in that case.
    return repositoryURL != nil && repository(entry) == repositoryURL
  }
  static func installNPM(
    _ change: Change, automatic: Bool, executable: String,
    run: Command = packageCommand, authorize: () throws -> Void
  ) throws {
    guard let spec = npmSpec(change.name, change.latest),
      let before = stableVersion(change.current), let after = stableVersion(change.latest),
      before.lexicographicallyPrecedes(after)
    else { throw stale }
    let inventory = ["ls", "--global", "--depth=0", "--long", "--json", "--ignore-scripts"]
    let options = ["--ignore-scripts", "--fetch-retries=1", "--maxsockets=2"]
    var repositoryURL: String?
    if automatic {
      guard npmPatch(change) else { throw stale }
      func registry(_ key: String) throws -> String {
        let data = try run(executable, ["config", "get", key, "--ignore-scripts"])
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      }
      let accepted = ["https://registry.npmjs.org", "https://registry.npmjs.org/"]
      guard try accepted.contains(registry("registry")) else { throw review }
      if change.name.hasPrefix("@"), let scope = change.name.split(separator: "/").first {
        let override = try registry(String(scope) + ":registry")
        guard override == "undefined" || accepted.contains(override) else { throw review }
      }
      let data = try run(executable, ["view", spec, "--json"] + options)
      guard let package = try JSONSerialization.jsonObject(with: data) as? [String: Any],
        package["name"] as? String == change.name, package["version"] as? String == change.latest,
        package["deprecated"] == nil, package["private"] as? Bool != true,
        let dist = package["dist"] as? [String: Any],
        dist["tarball"] as? String == registryTarball(change.name, version: change.latest),
        let integrity = dist["integrity"] as? String, integrity.hasPrefix("sha512-"),
        Data(base64Encoded: String(integrity.dropFirst(7)))?.count == 64
      else { throw review }
      if let scripts = package["scripts"] as? [String: Any],
        ["preinstall", "install", "postinstall"].contains(where: { scripts[$0] != nil })
      {
        throw review
      }
      repositoryURL = repository(package)
    }
    guard
      try installedNPM(
        run(executable, inventory), name: change.name, version: change.current,
        repositoryURL: repositoryURL, automatic: automatic)
    else { throw stale }
    try authorize()
    _ = try run(
      executable, ["install", "--global", "--no-audit", "--no-fund"] + options + ["--", spec])
    guard let data = try? run(executable, inventory),
      (try? installedNPM(
        data, name: change.name, version: change.latest,
        repositoryURL: repositoryURL, automatic: automatic)) == true
    else { throw unconfirmed }
  }
  static func brewReceipt(_ data: Data, change: Change, after: Bool) throws -> Bool {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return false
    }
    let expected = after ? change.latest : change.current
    if change.source == .cask {
      guard let entries = root["casks"] as? [[String: Any]], entries.count == 1,
        let cask = entries.first, cask["token"] as? String == change.name,
        cask["tap"] as? String == "homebrew/cask", cask["version"] as? String == change.latest,
        cask["pinned"] as? Bool != true, cask["installed"] as? String == expected
      else { return false }
      return true
    }
    guard change.source == .formula,
      let entries = root["formulae"] as? [[String: Any]], entries.count == 1,
      let formula = entries.first, formula["name"] as? String == change.name,
      formula["tap"] as? String == "homebrew/core", formula["pinned"] as? Bool == false,
      let installed = formula["installed"] as? [[String: Any]]
    else { return false }
    let versions = Set(installed.compactMap { $0["version"] as? String })
    return Set(expected.components(separatedBy: ", ")).isSubset(of: versions)
  }
  static func installBrew(
    _ change: Change, automatic: Bool, executable: String,
    run: Command = packageCommand,
    protect: @escaping ([String], () throws -> Void) throws -> Void = Rollback.update,
    authorize: () throws -> Void
  ) throws {
    guard change.asCask.valid, change.source == .formula || change.source == .cask else {
      throw review
    }
    let kind = change.source == .cask ? "--cask" : "--formula"
    let info = ["info", "--json=v2", kind, change.name]
    var targets = [String]()
    if automatic || change.source == .cask {
      let data = try run(executable, info)
      if change.source == .cask {
        targets = try Updates.automaticTargets(data, name: change.name)
        guard !automatic || !targets.isEmpty else { throw review }
      }
      if automatic {
        guard try brewReceipt(data, change: change, after: false),
          change.latest != "HEAD", change.latest != "latest"
        else { throw review }
      }
    }
    try protect(targets) {
      // Re-read the exact offer, including pin state, after any potentially slow cloning.
      let fresh = try parseBrew(run(executable, ["outdated", "--json=v2", kind, change.name]))
      guard fresh == [change] else { throw stale }
      try authorize()
      _ = try run(executable, ["upgrade", kind, change.name])
    }
    if automatic {
      guard let data = try? run(executable, info),
        (try? brewReceipt(data, change: change, after: true)) == true
      else { throw unconfirmed }
    }
  }
  static func apply(_ change: Change, automatic: Bool, authorize: () throws -> Void) -> String {
    do {
      switch change.source {
      case .cask, .formula:
        guard let brew = Updates.brew else { throw stale }
        try installBrew(change, automatic: automatic, executable: brew, authorize: authorize)
      case .npm:
        guard let npm else { throw stale }
        try installNPM(change, automatic: automatic, executable: npm, authorize: authorize)
      case .sparkle:
        guard let path = change.path, try !caskInventory().contains(path),
          candidate(URL(fileURLWithPath: path)) == change, try probe(path) == 0
        else { throw stale }
        try Rollback.update([path]) {
          try authorize()
          _ = try Tool.run(
            standalone, [path, "--check-immediately", "--user-agent-name", "Lightning McClean"],
            timeout: 900)
        }
      }
      return "\(change.name) · update command completed"
    } catch { return "\(change.name) · \(error.localizedDescription)" }
  }

  static func install(_ changes: [Change]) -> String {
    do {
      return try exclusive {
        changes.map { apply($0, automatic: false, authorize: {}) }.joined(separator: "\n")
      }
    } catch { return error.localizedDescription }
  }
  static func brewTask(_ action: String) throws -> String {
    guard let brew = Updates.brew else { throw ToolError("Homebrew not installed.") }
    let args: [String]
    switch action {
    case "Refresh Homebrew": args = ["update"]
    case "Doctor": args = ["doctor"]
    case "Preview cleanup": args = ["cleanup", "--dry-run"]
    default: throw ToolError("Unknown action.")
    }
    let (code, data) = try Tool.command(brew, args, brew: true, timeout: 300, includeErrors: true)
    let message = String(decoding: data.prefix(16000), as: UTF8.self)
    return "\(action) · status \(code)\n" + message
  }
}

// Exact argument matching keeps typos, unsupported preview flags and malformed snapshot
// invocations from ever falling through to scheduled installs.
enum UpdateInvocation: Equatable {
  case scheduled, preview, standaloneJSON
  case snapshot(String)
  init?(_ arguments: [String]) {
    switch arguments {
    case []: self = .scheduled
    case ["--preview"]: self = .preview
    case ["--standalone-json"], ["--preview", "--standalone-json"]: self = .standaloneJSON
    default:
      guard arguments.count == 2, arguments.first == "--snapshot", arguments[1].hasPrefix("/")
      else { return nil }
      self = .snapshot(arguments[1])
    }
  }
}

struct DailyReport {
  var entries = [Date().formatted()]
  let persist: (Data) throws -> Void
  mutating func checkpoint(_ entry: String, inProgress: Bool = true) throws {
    entries.append(entry)
    let warning =
      inProgress
      ? "\nIn progress or interrupted. Check versions and restore points before retrying." : ""
    try persist(Data((entries.joined(separator: "\n") + warning).utf8))
  }

  mutating func process(
    _ changes: [Change], note: String, initial: UpdatePolicy,
    current: () -> UpdatePolicy?, apply: @escaping (Change, () throws -> Void) -> String
  ) throws {
    entries.append("\(changes.count) available before updates · " + note)
    var pending = [Change]()
    for change in changes {
      let decision: String
      if initial.excluded.contains(change.id) {
        decision = "Paused"
      } else if initial.allows(change) {
        decision = "Automatic"
        pending.append(change)
      } else {
        decision = "Review"
      }
      entries.append(
        "\(change.source.rawValue) · \(change.name) · \(change.current) → \(change.latest) · \(decision)"
      )
    }
    var seen = Set<String>()
    for change in pending where seen.insert(change.id).inserted {
      guard let policy = current() else {
        try checkpoint("Stopped. Schedule or maintenance conditions changed.", inProgress: false)
        return
      }
      guard policy.allows(change) else {
        entries.append("\(change.name) · paused")
        continue
      }
      try checkpoint("Checking \(change.name) for installation…")
      let result = apply(change) {
        guard current()?.allows(change) == true else {
          throw ToolError("Paused. Schedule or maintenance conditions changed.")
        }
      }
      try checkpoint(result)
    }
    try checkpoint("Daily check finished.", inProgress: false)
  }
}
