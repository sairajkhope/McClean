import Foundation

// One short-lived subprocess per recursive listing. No resident client or cache.
final class RemoteLookup: @unchecked Sendable {
  private let lock = NSLock()
  private var process: Process?
  private var cancelled = false
  private static let bytes = 8 * 1024 * 1024

  func cancel() {
    lock.withLock {
      cancelled = true
      if let process, process.isRunning { process.terminate() }
    }
  }

  private func check() throws {
    if lock.withLock({ cancelled }) { throw CancellationError() }
  }

  func execute(_ executable: String, _ arguments: [String]) throws -> (Int32, Data) {
    let child = Process()
    let pipe = Pipe()
    let bin = URL(fileURLWithPath: executable).deletingLastPathComponent().path
    child.executableURL = URL(fileURLWithPath: executable)
    child.arguments = arguments
    child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    child.environment = [
      "HOME": NSHomeDirectory(), "USER": NSUserName(), "LANG": "en_US.UTF-8",
      "PATH": bin + ":/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    child.standardOutput = pipe
    child.standardError = FileHandle.nullDevice
    child.standardInput = FileHandle.nullDevice
    child.qualityOfService = .utility
    try lock.withLock {
      if cancelled { throw CancellationError() }
      try child.run()
      process = child
    }
    let timeout = DispatchWorkItem { [weak child] in
      if let child, child.isRunning { child.terminate() }
    }
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90, execute: timeout)
    defer {
      timeout.cancel()
      try? pipe.fileHandleForReading.close()
      if child.isRunning { child.terminate() }
      child.waitUntilExit()
      lock.withLock { process = nil }
    }
    var data = Data()
    while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
      try check()
      guard data.count + chunk.count <= Self.bytes else { throw RemoteInventory.full }
      data.append(chunk)
    }
    child.waitUntilExit()
    try check()
    return (child.terminationStatus, data)
  }

  static func arguments(_ provider: Provider, base: [String], duplicates: Bool) throws -> [String] {
    var args = [
      "lsjson", try Remote.location(provider, base), "--recursive", "--files-only",
      "--max-depth", String(RemoteInventory.depth), "--disable", "ListR", "--checkers", "2",
    ]
    if provider == .drive { args.append("--drive-skip-shortcuts") }
    if duplicates { args.append("--hash") }
    return args
  }

  func scan(
    account: RemoteAccount, base: [String], duplicates: Bool,
    fetch: (([String]) throws -> Data)? = nil
  ) throws -> RemoteInventory.Result {
    try check()
    let args = try Self.arguments(account.provider, base: base, duplicates: duplicates)
    let data = try fetch?(args) ?? account.run(args, lookup: self)
    try check()
    guard data.count <= Self.bytes else { throw RemoteInventory.full }
    let inventory = try JSONDecoder().decode(RemoteInventory.self, from: data)
    try check()
    return inventory.result(duplicates: duplicates, provider: account.provider)
  }
}

struct RemoteInventory: Decodable {
  static let depth = 12
  static let limit = 10_000
  static let full = ToolError(
    "This listing exceeds 10,000 files or 8 MiB. Choose a smaller folder.")

  private struct Listing: Decodable {
    let Path: String
    let Size: Int64
    let IsDir: Bool
    let Hashes: [String: String]?
    let ID: String?
    var valid: Bool {
      guard !IsDir, Path.utf8.count <= 4096 else { return false }
      let parts = Path.split(
        separator: "/", maxSplits: RemoteInventory.depth, omittingEmptySubsequences: false)
      return parts.count <= RemoteInventory.depth
        && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        && !Path.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    func fingerprint(provider: Provider) -> Fingerprint? {
      guard Size > 0, let hashes = Hashes, let ID, !ID.isEmpty else { return nil }
      for algorithm in provider == .dropbox ? ["dropbox", "sha256"] : ["sha256"] {
        guard
          let hash = hashes.first(where: {
            $0.key.lowercased().replacingOccurrences(of: "-", with: "") == algorithm
          })?.value, hash.utf8.count == 64,
          hash.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
          })
        else { continue }
        return Fingerprint(algorithm: algorithm, hash: hash.lowercased(), size: Size)
      }
      return nil
    }
  }

  private struct Fingerprint: Hashable {
    let algorithm: String, hash: String, size: Int64
  }

  struct Hit: Identifiable, Sendable {
    let path: String, size: Int64
    let group: Int?
    var id: String { path }
    var parent: [String] { path.split(separator: "/").dropLast().map(String.init) }
  }
  struct Result: Sendable {
    let hits: [Hit]
    let scanned: Int
    let skipped: Int
    let groups: Int
  }
  private var rows = [Listing]()
  private var skipped = 0

  init(from decoder: Decoder) throws {
    var list = try decoder.unkeyedContainer()
    guard (list.count ?? 0) <= Self.limit else { throw Self.full }
    var paths = Set<String>()
    var ids = Set<String>()
    while !list.isAtEnd {
      guard list.currentIndex < Self.limit else { throw Self.full }
      let file = try list.decode(Listing.self)
      guard file.valid, paths.insert(file.Path).inserted,
        file.ID.map({ $0.isEmpty || ids.insert($0).inserted }) ?? true
      else {
        skipped += 1
        continue
      }
      rows.append(file)
    }
  }

  func result(duplicates: Bool, provider: Provider) -> Result {
    let sorted = rows.sorted { a, b in a.Size != b.Size ? a.Size > b.Size : a.Path < b.Path }
    let scanned = rows.count + skipped
    if !duplicates {
      return Result(
        hits: sorted.map { Hit(path: $0.Path, size: $0.Size, group: nil) },
        scanned: scanned, skipped: skipped, groups: 0)
    }
    var buckets = [Fingerprint: [Int]]()
    var excluded = skipped
    for (i, row) in sorted.enumerated() {
      guard let key = row.fingerprint(provider: provider) else {
        excluded += 1
        continue
      }
      buckets[key, default: []].append(i)
    }
    let groups = buckets.values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] }
    var hits = [Hit]()
    for (number, group) in groups.enumerated() {
      for index in group {
        hits.append(Hit(path: sorted[index].Path, size: sorted[index].Size, group: number + 1))
      }
    }
    return Result(hits: hits, scanned: scanned, skipped: excluded, groups: groups.count)
  }
}
