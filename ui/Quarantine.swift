import CryptoKit
import SwiftUI

// Only the app can move a reviewed match. No code in the scanner, launch
// agent or agent protocol has access to this operation.
struct Quarantine: Sendable {
  struct Record: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let original, rule: String
    let date: Date
    let bytes: Int64
    let device: Int32
    let inode, parent: UInt64
    let digest: Data
    let automatic: Bool

    var held: String { id.uuidString + ".hold" }
    var manifest: String { id.uuidString + ".json" }
  }

  static let shared = Quarantine(base: home)
  let base: URL
  var directory: URL {
    base.appendingPathComponent("Library/Application Support/McClean/Quarantine", isDirectory: true)
  }

  private static let invalid = ToolError(
    "This file changed or cannot be safely moved. Rescan and review it in Finder.")
  private static let unavailable = ToolError("Cannot access private quarantine storage.")
  private static let openFlags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
  private static let renameFlags = UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)

  // Only personal files in these folders. A record never authorizes restoring
  // to an arbitrary location, a different parent directory or a linked path.
  private func permitted(_ path: String) -> Bool {
    let prefix = base.path + "/"
    guard path.hasPrefix(prefix), !path.utf8.contains(0) else { return false }
    let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count >= 2, ["Desktop", "Downloads", "Documents"].contains(String(parts[0])),
      !parts.contains(where: { $0.isEmpty || $0.hasPrefix(".") })
    else { return false }
    return !parts.dropLast().contains { part in
      ["app", "bundle", "framework", "photoslibrary", "pkg", "plugin", "kext"].contains(
        (String(part) as NSString).pathExtension.lowercased())
    }
  }

  private func lock<T>(create: Bool, _ operation: (Int32) throws -> T) throws -> T {
    if create {
      if base == home { try Background.prepare() }
      guard mkdir(directory.path, 0o700) == 0 || errno == EEXIST else { throw Self.unavailable }
    }
    let fd = open(directory.path, Self.openFlags | O_DIRECTORY)
    guard fd >= 0 else { throw Self.unavailable }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
      flock(fd, LOCK_EX | LOCK_NB) == 0
    else { throw Self.unavailable }
    return try operation(fd)
  }

  private func regular(_ fd: Int32) throws -> stat {
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_uid == getuid(), info.st_nlink == 1, info.st_flags & UInt32(SF_DATALESS) == 0,
      info.st_size > 0, info.st_size <= 256 * 1024 * 1024
    else { throw Self.invalid }
    return info
  }

  private func digest(_ fd: Int32, length: Int64) throws -> Data {
    var hash = SHA256()
    var offset: Int64 = 0
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while offset < length {
      let count = pread(fd, &buffer, min(buffer.count, Int(length - offset)), offset)
      guard count > 0 else { throw Self.invalid }
      buffer.withUnsafeBytes {
        hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<count]))
      }
      offset += Int64(count)
    }
    return Data(hash.finalize())
  }

  private func sameFile(_ info: stat, in folder: Int32, name: String) -> Bool {
    var current = stat()
    return fstatat(folder, name, &current, AT_SYMLINK_NOFOLLOW) == 0
      && current.st_dev == info.st_dev && current.st_ino == info.st_ino && current.st_nlink == 1
      && current.st_size == info.st_size
  }

  private func readRecord(_ id: UUID, in vault: Int32) throws -> Record {
    let fd = openat(vault, id.uuidString + ".json", Self.openFlags)
    guard fd >= 0 else { throw Self.unavailable }
    defer { close(fd) }
    let info = try regular(fd)
    guard info.st_size <= 16384, info.st_mode & 0o077 == 0 else { throw Self.unavailable }
    var data = Data(count: Int(info.st_size))
    let length = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
    guard length == info.st_size, let record = try? JSONDecoder().decode(Record.self, from: data),
      record.id == id, permitted(record.original)
    else { throw Self.unavailable }
    return record
  }

  struct Inventory: Sendable {
    var records = [Record]()
    var unreadable = 0
  }

  func list() throws -> Inventory {
    var info = stat()
    if lstat(directory.path, &info) != 0 && errno == ENOENT { return Inventory() }
    return try lock(create: false) { vault in
      let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      var result = Inventory()
      for name in files where name.hasSuffix(".hold") {
        if let id = UUID(uuidString: String(name.dropLast(5))),
          let record = try? readRecord(id, in: vault), name == record.held
        {
          result.records.append(record)
        } else {
          result.unreadable += 1
        }
      }
      result.records.sort { $0.date > $1.date }
      return result
    }
  }

  // Write the recovery record before moving anything. With both folder
  // descriptors pinned, no path component is resolved again in the rename.
  func isolate(
    _ item: Item, exclusions: CleanupExclusions, since: Date? = nil,
    stillAllowed: () -> Bool = { true }
  ) throws -> Record {
    guard item.complete, !item.directory, item.group == nil, !item.locked,
      permitted(item.path), !exclusions.blocks(item.path), item.unchanged,
      !FileManager.default.isUbiquitousItem(at: item.url),
      try item.url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal == true
    else { throw Self.invalid }
    try Model.verify([item])
    let parent = item.url.deletingLastPathComponent()
    let dir = open(parent.path, Self.openFlags | O_DIRECTORY)
    guard dir >= 0 else { throw Self.invalid }
    defer { close(dir) }
    let fd = openat(dir, item.name, Self.openFlags)
    guard fd >= 0 else { throw Self.invalid }
    defer { close(fd) }
    var folder = stat()
    let info = try regular(fd)
    guard fstat(dir, &folder) == 0, folder.st_uid == getuid(), folder.st_dev == info.st_dev,
      info.st_size == item.bytes, sameFile(info, in: dir, name: item.name), item.unchanged
    else { throw Self.invalid }
    if let since {
      let born = Double(info.st_birthtimespec.tv_sec) + Double(info.st_birthtimespec.tv_nsec) / 1e9
      guard parent.path == base.appendingPathComponent("Downloads").path,
        born >= since.timeIntervalSince1970, born <= Date().timeIntervalSince1970
      else { throw Self.invalid }
    }
    let record = Record(
      id: UUID(), original: item.path, rule: item.kind, date: Date(),
      bytes: info.st_size, device: info.st_dev, inode: info.st_ino, parent: folder.st_ino,
      digest: try digest(fd, length: info.st_size), automatic: since != nil)
    let data = try JSONEncoder().encode(record)
    guard data.count <= 16384 else { throw Self.invalid }
    return try lock(create: true) { vault in
      let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      guard files.lazy.filter({ $0.hasSuffix(".hold") }).prefix(256).count < 256 else {
        throw ToolError("Quarantine is full. Review the files already held.")
      }
      let receipt = openat(
        vault, record.manifest, O_WRONLY | O_CLOEXEC | O_CREAT | O_EXCL | O_NOFOLLOW_ANY, 0o600)
      guard receipt >= 0 else { throw Self.unavailable }
      var moved = false
      defer {
        close(receipt)
        if !moved { _ = unlinkat(vault, record.manifest, 0) }
      }
      guard data.withUnsafeBytes({ write(receipt, $0.baseAddress, $0.count) }) == data.count,
        fsync(receipt) == 0, try readRecord(record.id, in: vault) == record,
        sameFile(info, in: dir, name: item.name), item.unchanged, stillAllowed(),
        renameatx_np(dir, item.name, vault, record.held, Self.renameFlags) == 0
      else { throw Self.invalid }
      moved = true
      guard sameFile(info, in: vault, name: record.held), fchmod(fd, 0o600) == 0 else {
        // If a concurrent change occurred, never overwrite a replacement.
        if renameatx_np(vault, record.held, dir, item.name, Self.renameFlags) == 0 {
          moved = false
          throw Self.invalid
        }
        throw ToolError("Move interrupted. Review the quarantine record before continuing.")
      }
      return record
    }
  }

  // Restore never re-enables execution or replaces an existing file.
  func restore(_ record: Record) throws {
    try lock(create: false) { vault in
      guard try readRecord(record.id, in: vault) == record else { throw Self.invalid }
      let url = URL(fileURLWithPath: record.original)
      let parent = url.deletingLastPathComponent()
      let dir = open(parent.path, Self.openFlags | O_DIRECTORY)
      guard dir >= 0 else { throw Self.invalid }
      defer { close(dir) }
      let fd = openat(vault, record.held, Self.openFlags)
      guard fd >= 0 else { throw Self.invalid }
      defer { close(fd) }
      let held = try regular(fd)
      var folder = stat()
      guard fstat(dir, &folder) == 0, folder.st_uid == getuid(),
        folder.st_dev == record.device, folder.st_ino == record.parent,
        held.st_dev == record.device, held.st_ino == record.inode, held.st_size == record.bytes,
        held.st_mode & 0o7777 == 0o600, try digest(fd, length: held.st_size) == record.digest
      else { throw Self.invalid }
      let final = try regular(fd)
      guard held.st_ctimespec.tv_sec == final.st_ctimespec.tv_sec,
        held.st_ctimespec.tv_nsec == final.st_ctimespec.tv_nsec,
        sameFile(held, in: vault, name: record.held),
        renameatx_np(vault, record.held, dir, url.lastPathComponent, Self.renameFlags) == 0
      else {
        throw ToolError(
          "Couldn’t restore. Check the original folder and make sure the name is available.")
      }
      _ = unlinkat(vault, record.manifest, 0)
    }
  }
}

struct QuarantineView: View {
  @EnvironmentObject private var model: Model
  @EnvironmentObject private var monitor: Protection
  @Environment(\.dismiss) private var dismiss
  @State private var records = [Quarantine.Record]()
  @State private var busy = false
  @State private var failure = ""
  private enum Action: Identifiable {
    case isolate(Item)
    case restore(Quarantine.Record)
    var id: String {
      switch self {
      case .isolate(let file): file.id
      case .restore(let record): record.id.uuidString
      }
    }
  }
  @State private var action: Action?
  @State private var unreadable = 0

  private func refresh() async {
    do {
      let inventory = try await Task.detached(priority: .utility) { try Quarantine.shared.list() }
        .value
      records = inventory.records
      unreadable = inventory.unreadable
    } catch { failure = error.localizedDescription }
  }

  private func isolate(_ row: Item) {
    guard model.reviewPage == .malware, model.chosen.count == 1,
      model.chosen.first?.identity == row.identity, model.chosen.first?.id == row.id,
      !model.locked(row), !model.working, !model.scanning
    else { return }
    let exclusions = model.exclusions
    busy = true
    failure = ""
    Task {
      do {
        _ = try await Task.detached(priority: .userInitiated) {
          try Quarantine.shared.isolate(row, exclusions: exclusions)
        }.value
        if model.reviewPage == .malware && !model.working && !model.scanning
          && model.items.contains(where: { $0.id == row.id && $0.identity == row.identity })
        {
          model.finishCleanup([row], failures: [], local: false, cloud: false)
          model.receipt = "1 file moved to Quarantine"
        }
        monitor.matches?.items.removeAll { $0.id == row.id && $0.identity == row.identity }
        if monitor.matches?.items.isEmpty == true { monitor.matches = nil }
      } catch { failure = error.localizedDescription }
      await refresh()
      busy = false
    }
  }

  private func recover(_ record: Quarantine.Record) {
    busy = true
    failure = ""
    // Restoration is an affirmative user decision. Do not immediately
    // isolate the same item again in the next download event batch.
    monitor.automatic(false)
    Task {
      do {
        try await Task.detached(priority: .userInitiated) {
          try Quarantine.shared.restore(record)
        }.value
        if model.reviewPage == .malware {
          model.receipt = "Restored to the original folder. Rescan to check it."
        }
      } catch { failure = error.localizedDescription }
      await refresh()
      busy = false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Quarantine").sectionTitle()
      Text(
        "Hold a file in a private folder without execute permission. A match can be wrong. Never open an untrusted file."
      ).fixedSize(horizontal: false, vertical: true)
      if model.chosen.count == 1, let row = model.chosen.first {
        HStack {
          Image(systemName: "shield.lefthalf.filled").foregroundStyle(Color.sea)
          VStack(alignment: .leading, spacing: 3) {
            Text(row.name).fontWeight(.medium).lineLimit(1)
            Text(shortPath(row.path)).font(.caption).lineLimit(1).truncationMode(.middle)
              .foregroundStyle(Color.muted).help(row.path)
          }
          Spacer()
          Button("Isolate…") { action = .isolate(row) }.buttonStyle(ActionStyle())
            .disabled(model.locked(row))
        }.padding(12).panel()
      } else {
        Text("Select one match in Downloads, Desktop or Documents to isolate it.").foregroundStyle(
          Color.muted)
      }
      if unreadable > 0 {
        Text("\(unreadable) held files have unreadable records. They remain in quarantine.")
          .foregroundStyle(Color.caution).font(.callout)
      }
      if records.isEmpty {
        WorkflowState(
          symbol: "lock.shield",
          title: unreadable == 0 ? "No files in quarantine" : "No readable records",
          detail: "Files you isolate will appear here."
        ).panel()
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(records) { record in
              HStack {
                VStack(alignment: .leading, spacing: 4) {
                  Text(shortPath(record.original)).lineLimit(1).truncationMode(.middle)
                    .help(record.original)
                  Text(record.rule).lineLimit(1).font(.caption).foregroundStyle(Color.sea)
                  Text(
                    "\(record.automatic ? "Automatic" : "Manual") · \(size(record.bytes)) · \(record.date.formatted())"
                  )
                  .foregroundStyle(Color.muted).font(.caption)
                }
                Spacer()
                Button("Restore…") { action = .restore(record) }.buttonStyle(.bordered)
              }.padding(12)
              Divider()
            }
          }
        }.listSurface()
      }
      if !failure.isEmpty { Text(failure).foregroundStyle(Color.caution).font(.callout) }
      HStack {
        if busy { ProgressView().controlSize(.small) }
        Spacer()
        Button("Done") { dismiss() }.buttonStyle(ActionStyle()).keyboardShortcut(.cancelAction)
      }
    }.padding(22).frame(width: 548, height: 455).sheetSurface()
      .disabled(busy).interactiveDismissDisabled(busy)
      .onAppear { MenuSession.shared.operations += 1 }
      .onDisappear { MenuSession.shared.operations -= 1 }
      .task(id: monitor.isolated) { await refresh() }
      .alert(item: $action) { requested in
        switch requested {
        case .isolate(let row):
          return Alert(
            title: Text("Isolate this file?"),
            message: Text(
              "The entire file moves, including any archive contents. Restore returns it with owner-only, non-executable permissions.\n\n"
                + row.path),
            primaryButton: .default(Text("Isolate")) { isolate(row) }, secondaryButton: .cancel())
        case .restore(let record):
          return Alert(
            title: Text("Restore this file?"),
            message: Text(
              "Only restore a file you trust. Existing files are never overwritten. This turns off auto-isolation and leaves execute permission disabled.\n\n"
                + record.original),
            primaryButton: .default(Text("Restore")) { recover(record) }, secondaryButton: .cancel()
          )
        }
      }
  }
}
