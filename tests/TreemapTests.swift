import Foundation

@MainActor func treemapTests() async throws {
  func row(_ n: Int, _ bytes: Int64) -> Item {
    Item(
      path: "/Example/Folder-\(n)", kind: "Storage", token: "", identity: "",
      bytes: bytes, modified: 0, directory: true, complete: true, group: nil)
  }

  // Use stable ranges and highly skewed inputs. Paging should visit every
  // nonempty row once and preserve order without sorting the whole report.
  let rows =
    [row(0, 1_000_000_000)]
    + (1...100).map { row($0, 1000 - Int64($0)) }
    + [row(101, 1), row(102, 0)]
  precondition(StorageMap.page([], from: 0).isEmpty)
  precondition(StorageMap.page(rows, from: -1).isEmpty)
  precondition(StorageMap.page(rows, from: 0).count == 1)
  precondition(StorageMap.page(rows, from: 1).count == StorageMap.limit)
  precondition(StorageMap.page(rows, from: 102).isEmpty)
  precondition(StorageMap.layout(rows.prefix(1), in: .zero).isEmpty)
  precondition(StorageMap.layout(rows.suffix(1), in: CGSize(width: 10, height: 10)).isEmpty)
  var i = 0
  while i < rows.count - 1 {
    let entries = StorageMap.page(rows, from: i)
    precondition(!entries.isEmpty && entries.count <= StorageMap.limit && entries.startIndex == i)
    let total = entries.reduce(0.0) { $0 + Double($1.bytes) }
    for size in [
      CGSize(width: 630, height: 312), CGSize(width: 90, height: 880),
      CGSize(width: 300, height: 300),
    ] {
      let bounds = CGRect(origin: .zero, size: size)
      let frames = StorageMap.layout(entries, in: size)
      precondition(frames.count == entries.count)
      for (offset, rect) in frames.enumerated() {
        let weight = Double(rows[i + offset].bytes) / total
        let fraction = rect.width * rect.height / size.width / size.height
        precondition(abs(weight - fraction) < 1e-8)
        precondition(bounds.insetBy(dx: -0.001, dy: -0.001).contains(rect))
        for prior in frames.prefix(offset) {
          precondition(!prior.intersects(rect.insetBy(dx: 0.001, dy: 0.001)))
        }
      }
    }
    i = entries.endIndex
  }
  precondition(i == 102)

  // Only a fresh Large Files report can be used for cleanup. Simulate both
  // an obsolete storage result and a valid folder, never moving data.
  let fm = FileManager.default
  let root = URL(fileURLWithPath: fm.currentDirectoryPath)
    .appendingPathComponent("build/tests/Map-\(UUID().uuidString)")
  let child = root.appendingPathComponent("data")
  try fm.createDirectory(at: child, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  try Data("small".utf8).write(to: child.appendingPathComponent("note"))
  let model = Model()
  model.go(.space)
  model.folder = root
  let storage = try Worker().run(["space", root.path])
  model.report = storage
  let item = storage.items[0]
  precondition(StorageMap.canExplore(item) && StorageMap.canFindLargeFiles(item))
  for path in [
    "/Applications", "/Applications/Example.app", "/private/var/db",
    home.appendingPathComponent("Library/Caches").path, "/Projects/Example.photoslibrary",
  ] {
    let restricted = Item(
      path: path, kind: "Storage", token: "", identity: "", bytes: 1,
      modified: 0, directory: true, complete: true, group: nil)
    precondition(!StorageMap.canFindLargeFiles(restricted))
  }
  let old = Item(
    path: item.path, kind: item.kind, token: "", identity: "stale", bytes: 50_000_000,
    modified: 0, directory: true, complete: true, group: nil)
  StorageMap.findLargeFiles(old, in: model)
  precondition(model.page == .space && !model.scanning && model.notice != nil)
  model.notice = nil
  StorageMap.findLargeFiles(item, in: model)
  precondition(model.page == .large && model.folder.path == child.path && model.selected.isEmpty)
  for _ in 0..<500 where model.scanning { try await Task.sleep(for: .milliseconds(10)) }
  precondition(!model.scanning && model.notice == nil && model.report?.items.isEmpty == true)
  precondition(
    model.selected.isEmpty && fm.fileExists(atPath: child.appendingPathComponent("note").path))
  print("Treemap layout, paging and fresh scan handoff passed.")
}
