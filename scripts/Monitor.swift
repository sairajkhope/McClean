import AppKit
import CoreServices
import Foundation

// Batch FSEvents on the main queue. Signature compilation and I/O run off that queue.
private let fileTypes: Set<String> = [
  "command", "sh", "bash", "zsh", "scpt", "js", "jse", "mjs", "py", "pl", "rb", "jar", "pkg",
  "mpkg", "dmg", "dylib", "so", "bundle", "mobileconfig", "xpi", "crx", "workflow", "app",
  "applescript", "xip", "zip", "docm", "xlsm", "pdf", "rtf", "pptm", "html", "wasm",
  "tar", "gz", "tgz", "svgz", "docx", "xlsx", "pptx", "odt", "ods", "odp", "epub", "war",
  "apk", "ipa", "7z", "rar", "bz2", "tbz", "tbz2", "xz", "txz", "zst", "xar",
]
private final class Monitor {
  // Coalesce by path. Focused files take priority both on admission and dispatch.
  private var focused = [String: Int64]()
  private var other = [String: Int64]()
  private var pending: Int { focused.count + other.count }
  private static let batchBytes: Int64 = 256 * 1024 * 1024
  var busy = false
  var scheduled = false
  let worker = BatchWorker()
  func schedule() {
    guard !busy, !scheduled, pending > 0 else { return }
    scheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
      self.scheduled = false
      self.tick()
    }
  }
  var state = GuardStatus()
  let test: Bool
  let scanner: URL
  let output: URL
  let outputPrefix: String
  init(test: Bool, expanded: Bool, output: URL) {
    self.test = test
    self.output = output
    outputPrefix = output.path + "/"
    scanner = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
      .appendingPathComponent("scanner")
    state.expanded = expanded
  }
  func receive(_ path: String, flags: UInt32) {
    if flags & 7 != 0 { state.dropped += 1 }
    guard flags & UInt32(kFSEventStreamEventFlagItemIsFile) != 0,
      flags
        & UInt32(
          kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemModified
            | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemInodeMetaMod) != 0,
      !path.hasPrefix(outputPrefix), !path.hasPrefix("/dev/")
    else { return }
    var s = stat()
    guard lstat(path, &s) == 0 else {
      if errno == EACCES || errno == EPERM { state.skipped += 1 }
      return
    }
    guard (s.st_mode & S_IFMT) == S_IFREG, s.st_size > 0 else { return }
    let ext = (path as NSString).pathExtension.lowercased()
    let priority =
      (s.st_mode & 0o111) != 0 || fileTypes.contains(ext) || path.contains("/Contents/MacOS/")
      || path.contains("/LaunchAgents/") || path.contains("/LaunchDaemons/")
      || path.contains("/Downloads/")
    guard priority || state.expanded == true else { return }
    guard s.st_size <= Self.batchBytes else {
      state.skipped += 1
      return
    }
    if focused[path] != nil {
      focused[path] = s.st_size
      return
    }
    if other[path] != nil {
      if priority {
        other.removeValue(forKey: path)
        focused[path] = s.st_size
      } else {
        other[path] = s.st_size
      }
      return
    }
    if pending >= 2048 {
      state.dropped += 1
      guard priority, other.popFirst() != nil else { return }
    }
    if priority { focused[path] = s.st_size } else { other[path] = s.st_size }
    schedule()
  }
  private func nextBatch() -> [String] {
    var files = [String]()
    var remaining = Self.batchBytes
    // Use the observed size as an estimate. Rust checks size and identity again.
    func append(_ pending: inout [String: Int64]) {
      let start = files.count
      for (path, size) in pending {
        if files.count == 512 || (!files.isEmpty && size > remaining) { break }
        files.append(path)
        remaining -= size
      }
      for path in files.dropFirst(start) { pending.removeValue(forKey: path) }
    }
    append(&focused)
    if focused.isEmpty && remaining > 0 { append(&other) }
    return files
  }
  func save() {
    state.last = Date()
    let url = output.appendingPathComponent("monitor.json")
    if let data = try? JSONEncoder().encode(state) {
      if test {
        try? data.write(to: url, options: .atomic)
      } else {
        try? Background.store(data, at: url)
      }
    }
  }
  struct Batch: Decodable {
    let visited, skipped: Int
    let items: [Finding]
  }
  func tick() {
    guard !busy, pending > 0 else {
      if Date().timeIntervalSince(state.last) > 60 { save() }
      return
    }
    let files = nextBatch()
    busy = true
    let executable = scanner
    worker.run(executable, files) { result in
      DispatchQueue.main.async {
        self.busy = false
        defer {
          self.save()
          self.schedule()
        }
        guard let result else {
          self.state.errors += 1
          self.state.skipped += files.count
          return
        }
        self.state.scanned += result.visited
        self.state.skipped += result.skipped
        guard !result.items.isEmpty, !self.test else { return }
        let previous =
          (try? JSONDecoder().decode([Finding].self, from: Data(contentsOf: Background.alerts)))
          ?? []
        var seen = Set<String>()
        let next = (result.items + previous).filter { seen.insert($0.path).inserted }.prefix(100)
        do {
          try Background.store(JSONEncoder().encode(Array(next)), at: Background.alerts)
          DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("org.mcclean.findings"), object: nil, userInfo: nil,
            deliverImmediately: true)
          if NSRunningApplication.runningApplications(withBundleIdentifier: "org.mcclean.desktop")
            .isEmpty
          {
            let bundle = executable.deletingLastPathComponent().deletingLastPathComponent()
              .deletingLastPathComponent()
            if bundle.pathExtension == "app" {
              NSWorkspace.shared.openApplication(
                at: bundle, configuration: .init(), completionHandler: nil)
            }
          }
        } catch { self.state.errors += 1 }
      }
    }
  }
}

// Only the serial queue touches session state. Release compiled rules after six
// quiet seconds, or recycle after 60 batches to pick up new system signatures.
private final class BatchWorker {
  private let queue = DispatchQueue(label: "org.mcclean.batches", qos: .utility)
  private var session: Session?
  private var generation = 0

  private final class Session {
    let proc = Process()
    let input = Pipe()
    let out = Pipe()
    var launched = false
    var count = 0
    init(_ exe: URL) throws {
      proc.executableURL = exe
      proc.arguments = ["events-stream"]
      proc.standardInput = input
      proc.standardOutput = out
      proc.standardError = FileHandle.nullDevice
      try proc.run()
      launched = true
    }
    deinit {
      try? input.fileHandleForWriting.close()
      if proc.isRunning { proc.terminate() }
      if launched { proc.waitUntilExit() }
    }
    func send(_ files: [String]) throws -> Monitor.Batch {
      let deadline = DispatchWorkItem { [weak proc] in
        if let proc, proc.isRunning { proc.terminate() }
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: deadline)
      defer { deadline.cancel() }
      var request = try JSONEncoder().encode(files)
      request.append(10)
      try input.fileHandleForWriting.write(contentsOf: request)
      var data = Data()
      while data.last != 10 {
        let chunk = out.fileHandleForReading.availableData
        guard !chunk.isEmpty, data.count + chunk.count <= 8 * 1024 * 1024
        else { throw ToolError("Incomplete scan") }
        data.append(chunk)
      }
      count += 1
      return try JSONDecoder().decode(Monitor.Batch.self, from: data)
    }
  }
  func run(_ exe: URL, _ files: [String], done: @escaping (Monitor.Batch?) -> Void) {
    queue.async {
      do {
        if self.session?.proc.isRunning != true { self.session = try Session(exe) }
        let result = try self.session?.send(files)
        if self.session?.count == 60 { self.session = nil }
        self.generation += 1
        let token = self.generation
        self.queue.asyncAfter(deadline: .now() + 6) {
          if token == self.generation { self.session = nil }
        }
        done(result)
      } catch {
        self.session = nil
        done(nil)
      }
    }
  }
}
@main struct MonitorMain {
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    var arguments = Array(CommandLine.arguments.dropFirst())
    let expanded = arguments.last == "--all-files"
    if expanded { arguments.removeLast() }
    let test = arguments.count == 2 && arguments[0] == "--fixture" && arguments[1].hasPrefix("/")
    guard arguments.isEmpty || test else { exit(2) }
    let root = test ? arguments[1] : "/"
    guard test || Background.enabled(Background.guardLabel) else { return }
    let watch = Monitor(
      test: test, expanded: expanded,
      output: test ? URL(fileURLWithPath: root).appendingPathComponent("out") : Background.support)
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(watch).toOpaque(), retain: nil, release: nil,
      copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, n, raw, flags, _ in
      guard let info else { return }
      let watcher = Unmanaged<Monitor>.fromOpaque(info).takeUnretainedValue()
      let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
      for i in 0..<n {
        if let path = String(validatingCString: paths[i]) {
          watcher.receive(path, flags: flags[i])
        } else {
          watcher.state.dropped += 1
        }
      }
    }
    let options = UInt32(
      kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagIgnoreSelf
        | kFSEventStreamCreateFlagNoDefer)
    guard
      let stream = FSEventStreamCreate(
        nil, callback, &context, [root] as CFArray,
        FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.75, options)
    else { exit(2) }
    FSEventStreamSetDispatchQueue(stream, .main)
    guard FSEventStreamStart(stream) else { exit(3) }
    watch.save()
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(2))
    timer.setEventHandler { watch.save() }
    timer.resume()
    withExtendedLifetime((watch, timer, stream)) { dispatchMain() }
  }
}
