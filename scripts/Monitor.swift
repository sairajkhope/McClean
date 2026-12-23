import AppKit
import CoreServices
import Foundation

// Batch FSEvents on the main queue. Signature compilation and I/O run off that queue.
private let fileTypes: Set<String> = [
  "command", "sh", "bash", "zsh", "scpt", "js", "jse", "mjs", "py", "pl", "rb", "jar", "pkg",
  "mpkg", "dmg", "dylib", "so", "bundle", "mobileconfig", "xpi", "crx", "workflow", "app",
  "applescript", "xip", "zip", "docm", "xlsm", "pdf", "rtf", "pptm", "html", "wasm",
]
private final class Monitor {
  var waiting = Set<String>()
  var busy = false
  var scheduled = false
  let worker = BatchWorker()
  func schedule() {
    guard !busy, !scheduled, !waiting.isEmpty else { return }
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
  init(test: Bool, output: URL) {
    self.test = test
    self.output = output
    scanner = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
      .appendingPathComponent("scanner")
  }
  func receive(_ path: String, flags: UInt32) {
    if flags & 7 != 0 { state.dropped += 1 }
    guard flags & UInt32(kFSEventStreamEventFlagItemIsFile) != 0,
      flags
        & UInt32(
          kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemModified
            | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemInodeMetaMod) != 0,
      !path.hasPrefix(output.path + "/"), !path.hasPrefix("/dev/")
    else { return }
    guard !waiting.contains(path) else { return }
    var s = stat()
    guard lstat(path, &s) == 0 else {
      if errno == EACCES || errno == EPERM { state.skipped += 1 }
      return
    }
    guard (s.st_mode & S_IFMT) == S_IFREG, s.st_size > 0 else { return }
    let ext = (path as NSString).pathExtension.lowercased()
    if (s.st_mode & 0o111) != 0 || fileTypes.contains(ext) || path.contains("/Contents/MacOS/")
      || path.contains("/LaunchAgents/") || path.contains("/LaunchDaemons/")
      || path.contains("/Downloads/")
    {
      guard waiting.count < 2048 else {
        state.dropped += 1
        return
      }
      waiting.insert(path)
      schedule()
    }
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
    guard !busy, !waiting.isEmpty else {
      if Date().timeIntervalSince(state.last) > 60 { save() }
      return
    }
    let files = Array(waiting.prefix(512))
    waiting.subtract(files)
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
    let test = CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--fixture"
    let root = test ? CommandLine.arguments[2] : "/"
    guard test || Background.enabled(Background.guardLabel) else { return }
    let watch = Monitor(
      test: test,
      output: test ? URL(fileURLWithPath: root).appendingPathComponent("out") : Background.support)
    var context = FSEventStreamContext(
      version: 0, info: Unmanaged.passUnretained(watch).toOpaque(), retain: nil, release: nil,
      copyDescription: nil)
    let callback: FSEventStreamCallback = { _, info, n, raw, flags, _ in
      guard let info else { return }
      let watcher = Unmanaged<Monitor>.fromOpaque(info).takeUnretainedValue()
      let paths = raw.assumingMemoryBound(to: UnsafePointer<CChar>.self)
      for i in 0..<n {
        if let path = String(validatingCString: paths[i]) { watcher.receive(path, flags: flags[i]) }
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
