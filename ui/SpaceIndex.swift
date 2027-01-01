import CoreServices
import Foundation

// Session-scoped acceleration for one Space Explorer location. The scanner
// always enumerates the top level and validates each proposed reuse on disk.
@MainActor final class SpaceIndex {
  struct Result: Sendable {
    let report: Report
    let reused: Int
  }

  private struct Snapshot: Sendable {
    let root: Root
    let watch: Watch
    let rows: [Item]
    let expires: ContinuousClock.Instant
  }

  private var snapshot: Snapshot?
  private var timeout: Task<Void, Never>?
  private var generation: UInt64 = 0
  private let minimumVisited: Int

  init(minimumVisited: Int = 16_384) { self.minimumVisited = minimumVisited }

  func reset() {
    generation &+= 1
    timeout?.cancel()
    timeout = nil
    snapshot = nil
  }

  func scan(
    folder: URL, worker: Worker, force: Bool = false,
    progress: (@Sendable (Int) -> Void)? = nil
  ) async throws -> Result {
    // Take exclusive ownership of this watch until the scan completes. A failed,
    // superseded or cancelled operation cannot consume changes for the next scan.
    let previous = force || snapshot?.root.path != folder.path ? nil : snapshot
    reset()
    let token = generation
    let cutoff = minimumVisited
    let invalidate: @Sendable (UUID) -> Void = { [weak self] id in
      Task { @MainActor in
        if self?.snapshot?.watch.id == id { self?.reset() }
      }
    }
    let (result, next) = try await Task.detached(priority: .utility) {
      try await Self.refresh(folder, previous, cutoff, worker, progress, invalidate)
    }.value
    guard generation == token, !Task.isCancelled else { throw CancellationError() }
    if let next {
      snapshot = next
      let deadline = next.expires
      timeout = Task { [weak self] in
        do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        if self?.generation == token { self?.reset() }
      }
    }
    return result
  }

  nonisolated private static func refresh(
    _ folder: URL, _ previous: Snapshot?, _ cutoff: Int, _ worker: Worker,
    _ progress: (@Sendable (Int) -> Void)?, _ invalidate: @escaping @Sendable (UUID) -> Void
  ) async throws -> (Result, Snapshot?) {
    let start = ContinuousClock.now
    func full() throws -> (Result, Snapshot?) {
      let report = try worker.run(["space", folder.path], progress: progress)
      return (Result(report: report, reused: 0), nil)
    }
    guard let root = Root(folder) else { return try full() }
    let prior = previous.flatMap { $0.root == root && $0.expires > start ? $0 : nil }
    guard let watch = prior?.watch ?? Watch(root.path, invalidate: invalidate) else {
      return try full()
    }

    func key(_ row: Item) -> String {
      // URL(fileURLWithPath:) may stat the path simply to infer its type.
      (row.path as NSString).lastPathComponent.lowercased()
    }
    var candidates = [Item]()
    if let prior {
      // FlushSync drains the daemon. A very recent write can still be on its
      // way out of the kernel. Allow one delivery interval before flushing.
      try await Task.sleep(for: .milliseconds(20))
      guard let changes = watch.drain() else { return try full() }
      if ContinuousClock.now < prior.expires {
        candidates = prior.rows.filter { !changes.contains(key($0)) }
      }
    }
    let args = [candidates.isEmpty ? "space" : "space-refresh", root.path]
    let report = try worker.run(
      args, verify: candidates.isEmpty ? nil : candidates, progress: progress)
    let count = report.reused ?? 0
    let result = Result(report: report, reused: count)
    guard let changes = watch.drain(), Root(folder) == root else {
      if count > 0 { throw ScanError("Folder changed during refresh. Run a full scan.") }
      return (result, nil)
    }
    if count > 0 && candidates.contains(where: { changes.contains(key($0)) }) {
      throw ScanError("A reused folder changed during refresh. Run a full scan.")
    }
    // A clean scan that is cheaper than incremental validation needs no watch.
    guard count > 0 || report.visited >= cutoff else { return (result, nil) }
    var rows = [Item]()
    var budget = 512 * 1024
    for row in report.items
    where row.reusable == true && row.complete && row.directory
      && row.kind == "Storage" && row.group == nil
    {
      guard rows.count < 1024, budget >= 256 else { break }
      let cost = 256 + row.path.utf8.count + row.token.utf8.count + row.identity.utf8.count
      guard cost <= budget && !changes.contains(key(row)) else { continue }
      rows.append(row)
      budget -= cost
    }
    guard !rows.isEmpty else { return (result, nil) }
    // Never prolong the original deadline by repeatedly asking for a refresh.
    let deadline = count > 0 ? (prior?.expires ?? start) : start.advanced(by: .seconds(120))
    return (result, Snapshot(root: root, watch: watch, rows: rows, expires: deadline))
  }

  private struct Root: Equatable, Sendable {
    let path: String
    let device: dev_t
    let inode: ino_t

    init?(_ folder: URL) {
      let path = folder.path
      var meta = stat()
      var volume = statfs()
      guard path != "/", Background.physicalPath(folder) == path,
        lstat(path, &meta) == 0, meta.st_mode & S_IFMT == S_IFDIR,
        access(path, R_OK | X_OK) == 0,
        statfs(path, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
        withUnsafeBytes(of: volume.f_fstypename, { $0.starts(with: "apfs\0".utf8) })
      else { return nil }
      self.path = path
      device = meta.st_dev
      inode = meta.st_ino
    }
  }

  // Accessed only on the FSEvents callback queue. Retain at most one folded
  // top-level name per changed subtree, never individual event paths.
  private final class Changes {
    let prefix: String
    var dirty = Set<String>()
    // Release even a busy stream promptly once the cache cannot be reused.
    let invalidate: @Sendable () -> Void
    var invalid = false {
      didSet { if invalid && !oldValue { invalidate() } }
    }
    var events = 0

    init(_ path: String, invalidate: @escaping @Sendable () -> Void) {
      prefix = path + "/"
      self.invalidate = invalidate
    }

    func receive(_ path: String, _ flags: UInt32) {
      let unsafe = UInt32(
        kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
          | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
          | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount
          | kFSEventStreamEventFlagUnmount | kFSEventStreamEventFlagItemIsHardlink
          | kFSEventStreamEventFlagItemIsLastHardlink)
      events += 1
      guard flags & unsafe == 0, path.hasPrefix(prefix), events <= 4096, dirty.count < 1024,
        let name = path.dropFirst(prefix.count).split(separator: "/", maxSplits: 1).first
      else {
        invalid = true
        dirty.removeAll()
        return
      }
      dirty.insert(name.lowercased())
    }
  }

  // A scan has exclusive use of this object. The stream retains Changes in its
  // context independently, so callbacks can finish safely during teardown.
  private final class Watch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "org.mcclean.space-index", qos: .utility)
    private let changes: Changes
    private let stream: FSEventStreamRef

    let id = UUID()

    init?(_ path: String, invalidate: @escaping @Sendable (UUID) -> Void) {
      let id = self.id
      let state = Changes(path) { invalidate(id) }
      var context = FSEventStreamContext(
        version: 0, info: Unmanaged.passUnretained(state).toOpaque(),
        retain: { info in
          guard let info else { return nil }
          _ = Unmanaged<Changes>.fromOpaque(info).retain()
          return info
        },
        release: { info in
          if let info { Unmanaged<Changes>.fromOpaque(info).release() }
        },
        copyDescription: nil)
      let callback: FSEventStreamCallback = { _, info, count, raw, flags, _ in
        guard let info else { return }
        let state = Unmanaged<Changes>.fromOpaque(info).takeUnretainedValue()
        let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        for i in 0..<count {
          if state.invalid { break }
          guard let path = String(validatingCString: paths[i]) else {
            state.invalid = true
            break
          }
          state.receive(path, flags[i])
        }
      }
      let options = UInt32(
        kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
          | kFSEventStreamCreateFlagNoDefer)
      guard
        let stream = FSEventStreamCreate(
          nil, callback, &context, [path] as CFArray,
          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0, options)
      else { return nil }
      FSEventStreamSetDispatchQueue(stream, queue)
      guard FSEventStreamStart(stream) else {
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        return nil
      }
      self.stream = stream
      changes = state
    }

    func drain() -> Set<String>? {
      FSEventStreamFlushSync(stream)
      return queue.sync {
        guard !changes.invalid else { return nil }
        let dirty = changes.dirty
        changes.dirty = []
        changes.events = 0
        return dirty
      }
    }

    deinit {
      FSEventStreamStop(stream)
      FSEventStreamInvalidate(stream)
      FSEventStreamRelease(stream)
    }
  }
}
