import CoreGraphics
import Foundation
import ImageIO

// Generated geometric swatches make the comparison independent of a Photos
// library or any user-owned image. The only file moves are simulated.
@MainActor func photoTests() async throws {
  let fm = FileManager.default
  let folder = URL(fileURLWithPath: fm.currentDirectoryPath)
    .appendingPathComponent("build/Photo-" + UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: folder, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: folder) }

  func draw(
    _ name: String, side: Int, reversed: Bool = false, plain: Bool = false,
    edit: Bool = false
  ) throws {
    let source = folder.appendingPathComponent(name)
    try fm.createDirectory(
      at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
    let bitmap = CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 4 * side,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    bitmap.setFillColor(gray: edit ? 0.93 : 0.98, alpha: 1)
    bitmap.fill(CGRect(x: 0, y: 0, width: side, height: side))
    if !plain {
      bitmap.setFillColor(red: 0.14, green: 0.24, blue: 0.19, alpha: 1)
      let left = reversed ? side / 2 : 0
      bitmap.fill(CGRect(x: left, y: 0, width: side / 2, height: side))
      bitmap.fill(CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
      if edit {
        bitmap.setFillColor(gray: 0.56, alpha: 1)
        bitmap.fill(CGRect(x: side / 2, y: side / 2, width: side / 16, height: side / 16))
      }
    }
    let type = source.pathExtension == "jpg" ? "public.jpeg" : "public.png"
    let dest = CGImageDestinationCreateWithURL(source as CFURL, type as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, bitmap.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
  }

  try draw("Original.png", side: 256)
  try draw("Versions/Smaller.png", side: 128)
  try draw("Versions/Édit.jpg", side: 192, edit: true)
  try draw("Different.png", side: 256, reversed: true)
  try draw("Blank.png", side: 256, plain: true)
  try draw("Hidden.photoslibrary/Photo.png", side: 128)
  try draw(".hidden/Photo.png", side: 128)
  try Data("broken".utf8).write(to: folder.appendingPathComponent("broken.png"))
  try fm.createSymbolicLink(
    at: folder.appendingPathComponent("Linked.png"),
    withDestinationURL: folder.appendingPathComponent("Original.png"))
  do {
    _ = try PhotoReport.scan(
      folder: folder.appendingPathComponent("Hidden.photoslibrary"),
      worker: Worker()
    ) { _, _ in }
    fatalError("Read a protected library")
  } catch is ScanError {}
  let report = try await Task.detached {
    try PhotoReport.scan(folder: folder, worker: Worker()) { _, _ in }
  }.value
  precondition(report.compared == 4 && report.skipped >= 3 && !report.limited)
  precondition(report.groups.count == 1)
  let group = report.groups[0].items
  precondition(Set(group.map(\.name)) == ["Original.png", "Smaller.png", "Édit.jpg"])
  precondition(group.allSatisfy { $0.group == nil && $0.kind == "Photos" })
  let paths = Set(group.map(\.id))
  let target = group[0]
  let keeper = group[1]
  let none = CleanupExclusions([])
  do {
    _ = try report.move(paths, exclusions: none) { _ in fatalError("Removed an entire photo group")
    }
    fatalError("Allowed an empty keeper set")
  } catch is ScanError {}
  do {
    _ = try report.move([target.path], exclusions: CleanupExclusions([folder.path])) {
      _ in fatalError("Moved an excluded photo")
    }
    fatalError("Accepted an exclusion")
  } catch is ScanError {}
  var moved = [String]()
  let failures = try report.move([target.path], exclusions: none) { moved.append($0.path) }
  precondition(moved == [target.path] && failures.isEmpty)
  var leftover = report
  leftover.discard([target.path])
  precondition(leftover.groups[0].items.count == 2)
  leftover.discard([keeper.path])
  precondition(leftover.groups.isEmpty)
  try Data("changed keeper".utf8).write(to: keeper.url)
  do {
    _ = try report.move([target.path], exclusions: none) { _ in
      fatalError("Changed keeper accepted")
    }
    fatalError("Failed to verify retained photo")
  } catch is ScanError {}
  let cancelled = Task.detached {
    withUnsafeCurrentTask { $0?.cancel() }
    return try PhotoReport.scan(folder: folder, worker: Worker()) { _, _ in }
  }
  do {
    _ = try await cancelled.value
    fatalError("Canceled photo operation returned results")
  } catch is CancellationError {}
  print(
    "Similar Photos passed resized, edited, unrelated, excluded, changed-keeper and cancellation checks."
  )
}
