import Foundation

@main struct Timing {
  @MainActor static func main() async throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
      "build/bench/fixture-" + UUID().uuidString)
    let child = root.appendingPathComponent("folder")
    try fm.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    for i in 0..<1024 {
      let url = child.appendingPathComponent("Sample-\(i)")
      try Data().write(to: url)
      let handle = try FileHandle(forWritingTo: url)
      try handle.truncate(atOffset: i % 2 == 0 ? 55_000_000 : 110_000_000)
      try handle.close()
    }
    let model = Model()
    func wait() async throws {
      while model.scanning { try await Task.sleep(for: .microseconds(100)) }
      precondition(model.notice == nil)
    }
    var disk = [Double]()
    var memory = [Double]()
    model.go(.large)
    model.folder = child
    for _ in 0..<11 {
      model.setThreshold(50)
      let start = ProcessInfo.processInfo.systemUptime
      model.scan()
      try await wait()
      precondition(model.review.rows.count == 1024)
      disk.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
      let t = ProcessInfo.processInfo.systemUptime
      model.setThreshold(100)
      precondition(!model.scanning && model.review.rows.count == 512)
      memory.append((ProcessInfo.processInfo.systemUptime - t) * 1000)
    }
    print("Median ms: full scan", disk.sorted()[5], "raise threshold", memory.sorted()[5])
  }
}
