import Foundation

// A missing UUID is the original single-account layout. New links always use a
// fresh opaque key. Neither the display name nor a path from a listing can
// select a configuration file.
struct RemoteAccount: Identifiable, Hashable, Sendable {
  let provider: Provider
  let key: UUID?
  let label: String

  init(_ provider: Provider, key: UUID? = nil, label: String = "Default") {
    self.provider = provider
    self.key = key
    self.label = label
  }

  var id: String { provider.backend + (key.map { "-" + $0.uuidString } ?? "") }
  var preference: String { "cloud.nickname." + id }
  var config: URL { file(in: Self.directory) }
  var linked: Bool { FileManager.default.fileExists(atPath: config.path) }
  static var directory: URL { Background.support.appendingPathComponent("Accounts") }

  func file(in directory: URL) -> URL {
    directory.appendingPathComponent(id + ".conf")
  }

  static func accepts(_ label: String, among accounts: [Self]) -> Bool {
    !label.isEmpty && label.count <= 40 && label.utf8.count <= 160
      && label == label.trimmingCharacters(in: .whitespacesAndNewlines)
      && !label.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
      && !accounts.contains { $0.label.localizedCaseInsensitiveCompare(label) == .orderedSame }
  }

  static func discover(
    _ provider: Provider, in directory: URL = Self.directory, defaults: UserDefaults = .standard
  ) -> [Self] {
    guard Background.physicalPath(directory) == directory.path,
      let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
    else { return [] }
    let prefix = provider.backend + "-"
    let legacy = Self(provider)
    let hasLegacy = names.contains(legacy.file(in: directory).lastPathComponent)
    var accounts = [Self]()
    for name in names where name.hasPrefix(prefix) && name.hasSuffix(".conf") {
      guard let key = UUID(uuidString: String(name.dropFirst(prefix.count).dropLast(5))) else {
        continue
      }
      let account = Self(provider, key: key)
      guard account.file(in: directory).lastPathComponent == name else { continue }
      let fallback = "Account " + key.uuidString.prefix(8)
      let label = defaults.string(forKey: account.preference) ?? ""
      let reserved =
        hasLegacy && label.localizedCaseInsensitiveCompare(legacy.label) == .orderedSame
      accounts.append(
        Self(
          provider, key: key, label: !reserved && accepts(label, among: accounts) ? label : fallback
        ))
    }
    accounts.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    if hasLegacy {
      accounts.insert(legacy, at: 0)
    }
    return accounts
  }

  func disconnect() throws {
    try Background.prepare(Self.directory)
    try removeCredentials(in: Self.directory)
  }

  func removeCredentials(in directory: URL, defaults: UserDefaults = .standard) throws {
    let config = file(in: directory)
    let files = [config.appendingPathExtension("old"), config]
    for url in files { try Background.secure(url, allowMissing: true) }
    for url in files {
      guard unlink(url.path) == 0 || errno == ENOENT else {
        throw ToolError("Could not disconnect this account.")
      }
    }
    defaults.removeObject(forKey: preference)
  }

  // A session captures this value before dispatch. It cannot be redirected by
  // changing the selected account while a refresh or removal is in progress.
  func request(_ p: Provider, _ args: [String]) throws -> Data {
    guard p == provider else { throw ToolError("Account and provider do not match.") }
    return try run(args)
  }

  func arguments(_ args: [String]) -> [String] {
    args + [
      "--config", config.path, "--retries", "1", "--low-level-retries", "2", "--timeout",
      "30s", "--ask-password=false",
    ]
  }

  func run(_ args: [String], lookup: RemoteLookup? = nil) throws -> Data {
    guard let exe = Remote.executable else {
      throw ToolError("Install rclone to use direct accounts.")
    }
    try Background.prepare(Self.directory)
    try Background.secure(config, allowMissing: args.first == "config")
    try Background.secure(config.appendingPathExtension("old"), allowMissing: true)
    let result: (Int32, Data)
    if let lookup {
      result = try lookup.execute(exe, arguments(args))
    } else {
      result = try Tool.command(
        exe, arguments(args), brew: true, timeout: args.first == "config" ? 300 : 90)
    }
    guard result.0 == 0 else {
      throw ToolError(
        "Request failed. Check access, your connection and the installed rclone version.")
    }
    try Background.secure(config)
    try Background.secure(config.appendingPathExtension("old"), allowMissing: true)
    return result.1
  }

  func connect() throws {
    guard key != nil, !linked else { throw ToolError("Account already linked.") }
    do {
      _ = try run([
        "config", "create", String(provider.prefix.dropLast()), provider.backend,
        "config_is_local=true", "--no-output",
      ])
      _ = try run(["lsjson", provider.prefix, "--stat"])
      UserDefaults.standard.set(label, forKey: preference)
    } catch {
      try? disconnect()
      throw error
    }
  }
}
