import AppKit

enum Source: String, CaseIterable, Codable, Sendable {
  case cask = "Casks"
  case formula = "Formulae"
  case npm = "npm"
  case sparkle = "Standalone"
}
struct Change: Identifiable, Sendable {
  let source: Source
  let name: String
  let current: String
  let latest: String
  var path: String?
  var id: String { source.rawValue + "|" + (path ?? name) }
  var asCask: Cask {
    Cask(name: name, installed_versions: [current], current_version: latest, pinned: false)
  }
}
struct UpdatePolicy: Codable, Sendable {
  var install = Set<Source>()
  var refreshBrew = false
  var quietOnly: Bool?
  var quiet: Bool { quietOnly ?? true }
  var excluded = Set<String>()
  static let url = Background.support.appendingPathComponent("policy.json")
  static func load() -> Self {
    guard (try? Background.secure(url)) != nil else { return Self() }
    return (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url))) ?? Self()
  }
  func save() throws { try Background.store(JSONEncoder().encode(self), at: Self.url) }
  func allows(_ change: Change) -> Bool {
    install.contains(change.source) && change.source != .npm && !excluded.contains(change.id)
  }
}

enum Maintenance {
  static var npm: String? {
    ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
  }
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
          source: source, name: $0.name, current: $0.installed_versions.joined(separator: ", "),
          latest: $0.current_version)
      }
    }
    return results
  }
  static func npmSpec(_ name: String, _ version: String) -> String? {
    guard name.wholeMatch(of: #/(@[a-z0-9][a-z0-9._-]*\/)?[a-z0-9][a-z0-9._-]*/#) != nil,
      version.wholeMatch(of: #/[0-9]+\.[0-9]+\.[0-9]+/#) != nil,
      !["npm", "corepack", "node"].contains(name)
    else { return nil }
    return name + "@" + version
  }
  static func parseNPM(_ data: Data) throws -> [Change] {
    struct Version: Decodable {
      let current: String?
      let wanted: String?
    }
    let values = try JSONDecoder().decode([String: Version].self, from: data)
    return values.compactMap { key, v in
      guard let current = v.current, let wanted = v.wanted, current != wanted,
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
      (try? Tool.run(
        "/usr/bin/codesign", ["--verify", "--strict", "-R=anchor apple generic", url.path])) != nil
    else { return nil }
    return Change(
      source: .sparkle, name: url.deletingPathExtension().lastPathComponent, current: version,
      latest: "Signed update", path: url.path)
  }
  static func probe(_ path: String) throws -> Int32 {
    try Tool.command(standalone, [path, "--probe", "--user-agent-name", "McClean"], timeout: 35).0
  }
  static func check() -> ([Change], String) {
    var results = [Change]()
    var notes = [String]()
    var managed = Set<String>()
    var inventoryOK = true
    if let brew = Updates.brew {
      do { results += try parseBrew(Tool.run(brew, ["outdated", "--json=v2"], brew: true)) } catch {
        notes.append("Homebrew check failed.")
      }
      do {
        managed = try managedPaths(
          Tool.run(brew, ["info", "--cask", "--installed", "--json=v2"], brew: true))
      } catch {
        inventoryOK = false
        notes.append("Could not distinguish casks from standalone apps.")
      }
    } else {
      notes.append("Homebrew unavailable.")
    }
    if let npm {
      do {
        let (code, data) = try Tool.command(
          npm, ["outdated", "--global", "--json", "--ignore-scripts", "--fetch-retries=1"],
          brew: true, timeout: 90)
        guard [0, 1].contains(code),
          let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          obj["error"] == nil
        else { throw ToolError("npm unavailable") }
        results += try parseNPM(data)
      } catch { notes.append("Global npm check failed.") }
    }
    if inventoryOK {
      var failures = 0
      var checks = 0
      for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
        let urls =
          (try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
            options: .skipsHiddenFiles)) ?? []
        for url in urls where !managed.contains(url.path) {
          guard let c = candidate(url) else { continue }
          checks += 1
          switch try? probe(url.path) {
          case 0: results.append(c)
          case 4: break
          default: failures += 1
          }
        }
      }
      notes.append("\(checks) signed feeds checked · \(failures) need review")
    }
    return (results.sorted { $0.id < $1.id }, notes.joined(separator: " "))
  }
  static func install(_ changes: [Change], automatic: Bool) -> String {
    var messages = [String]()
    for change in changes {
      if automatic && (!DailyJob.enabled || !UpdatePolicy.load().allows(change)) { continue }
      if automatic && UpdatePolicy.load().quiet && QuietTime.reason != nil {
        messages.append("Stopped before next update because maintenance conditions changed.")
        break
      }
      do {
        switch change.source {
        case .cask:
          messages.append(
            Updates.install([change.asCask], automatic: automatic, protect: Rollback.update))
          continue
        case .formula:
          guard change.asCask.valid, let brew = Updates.brew else { continue }
          if automatic {
            let metadata = try Tool.run(
              brew, ["info", "--formula", "--json=v2", change.name], brew: true)
            guard let obj = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
              let entries = obj["formulae"] as? [[String: Any]], entries.count == 1,
              let first = entries.first,
              first["tap"] as? String == "homebrew/core", first["pinned"] as? Bool == false,
              first["name"] as? String == change.name
            else { throw ToolError("Review required") }
          }
          _ = try Tool.run(brew, ["upgrade", "--formula", change.name], brew: true)
        case .npm:
          guard !automatic, let npm, let spec = npmSpec(change.name, change.latest) else {
            continue
          }
          _ = try Tool.run(
            npm, ["install", "--global", "--ignore-scripts", "--no-audit", "--no-fund", spec],
            brew: true)
        case .sparkle:
          guard let path = change.path,
            candidate(URL(fileURLWithPath: path))?.current == change.current,
            !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.path == path })
          else { throw ToolError("Quit app or recheck") }
          try Rollback.update([path]) {
            _ = try Tool.run(
              standalone, [path, "--check-immediately", "--user-agent-name", "McClean"])
          }
        }
        messages.append("\(change.name) · update command completed")
      } catch { messages.append("\(change.name) · \(error.localizedDescription)") }
    }
    return messages.joined(separator: "\n")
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
    let (code, data) = try Tool.command(brew, args, brew: true, includeErrors: true)
    let message = String(decoding: data.prefix(16000), as: UTF8.self)
    return "\(action) · status \(code)\n" + message
  }
}
