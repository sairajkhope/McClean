import Darwin
import SwiftUI

enum Page: String, CaseIterable, Identifiable {
  case developer = "Developer Cleanup"
  case history = "Storage Time Machine"
  case battery = "Battery Detective"
  case privacy = "Privacy Dashboard"
  case home = "Overview"
  case smart = "Smart Scan"
  case cleanup = "System Junk"
  case large = "Large Files"
  case duplicates = "Duplicates"
  case apps = "Uninstaller"
  case space = "Space Explorer"
  case startup = "Startup Items"
  case cloud = "Cloud Cleanup"
  case malware = "Protection"
  case remote = "Cloud Accounts"
  case updates = "App & CLI Updates"
  case monitor = "System Monitor"
  var id: String { rawValue }
  var command: String {
    switch self {
    case .developer: "developer"
    case .cloud: "cloud"
    case .malware: "malware"
    case .cleanup: "cleanup"
    case .large: "large"
    case .duplicates: "duplicates"
    case .apps: "apps"
    case .space: "space"
    case .startup: "startup"
    default: "smart"
    }
  }
  var symbol: String {
    switch self {
    case .developer: "chevron.left.forwardslash.chevron.right"
    case .battery: "battery.75percent"
    case .history: "clock.arrow.circlepath"
    case .privacy: "hand.raised"
    case .remote: "network"
    case .cloud: "icloud"
    case .malware: "shield.lefthalf.filled"
    case .updates: "arrow.down.circle"
    case .home: "square.grid.2x2.fill"
    case .smart: "viewfinder"
    case .cleanup: "trash"
    case .large: "doc.text"
    case .duplicates: "square.on.square"
    case .apps: "app.dashed"
    case .space: "chart.pie"
    case .startup: "bolt"
    case .monitor: "waveform.path.ecg"
    }
  }
  var description: String {
    switch self {
    case .developer:
      "Review generated files and model downloads. Quit active builds and check for custom files first."
    case .cloud:
      "Review synced files and local duplicates. Online-only sizes count toward cloud storage."
    case .malware: "Check files up to 256 MiB with local XProtect rules. Archives are not unpacked."
    case .cleanup:
      "Review user caches, logs, Xcode builds and device symbols. Quit affected apps first."
    case .large: "Find files over a size limit. Older files were last modified over 180 days ago."
    case .duplicates: "Find identical files by content. One copy per group is always kept."
    case .apps: "Select an app to review matching Library files. Quit the app before removal."
    case .space: "Explore storage by folder. Open a row to see what’s inside."
    case .startup: "Third-party launch agents and daemons. A listed job may be inactive."
    default: "Review generated files, installers and large downloads before cleaning."
    }
  }
  var folder: Bool { [.developer, .large, .duplicates, .space, .malware, .cloud].contains(self) }
  var review: Bool { self != .space && self != .startup }
}

func size(_ bytes: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
func shortPath(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
let home = FileManager.default.homeDirectoryForCurrentUser

struct Item: Identifiable, Codable, Sendable {
  let path, kind, token, identity: String
  let bytes, modified: Int64
  let directory, complete: Bool
  let group: String?
  var id: String { path }
  var url: URL { URL(fileURLWithPath: path) }
  var name: String { url.lastPathComponent }
  var appID: String? {
    guard kind == "Applications",
      let data = try? Data(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
      let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return nil }
    return info["CFBundleIdentifier"] as? String
  }
  // Recheck the top-level identity just before each separate Finder move.
  var unchanged: Bool {
    var m = stat()
    guard lstat(path, &m) == 0 else { return false }
    return identity
      == "\(UInt32(bitPattern:m.st_dev))-\(m.st_ino)-\(m.st_ctimespec.tv_sec)-\(m.st_ctimespec.tv_nsec)"
  }
  var locked: Bool {
    !complete || url.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
      || appID == Bundle.main.bundleIdentifier && appID != nil
  }
}

struct Report: Codable, Sendable {
  var items: [Item]
  let skipped, visited, millis: Int
  let signatures: Int?
}

struct ScanError: LocalizedError {
  let errorDescription: String?
  init(_ s: String) { errorDescription = s }
}

// The helper has no deletion API. Stopping it cancels outstanding filesystem work.
final class Worker: @unchecked Sendable {
  private let process = Process()
  private let lock = NSLock()
  private var cancelled = false
  func cancel() {
    lock.withLock {
      cancelled = true
      if process.isRunning { process.terminate() }
    }
  }
  func run(_ args: [String], verify: [Item]? = nil, progress: (@Sendable (Int) -> Void)? = nil)
    throws -> Report
  {
    guard let exe = Bundle.main.url(forAuxiliaryExecutable: "scanner") else {
      throw ScanError("Missing scanner. Rebuild McClean.")
    }
    let out = Pipe()
    let err = Pipe()
    let input = Pipe()
    process.executableURL = exe
    process.arguments = args
    process.standardOutput = out
    process.standardError = err
    process.qualityOfService = .utility
    if let progress {
      var env = ProcessInfo.processInfo.environment
      env["MCCLEAN_PROGRESS"] = "1"
      process.environment = env
      err.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty {
          handle.readabilityHandler = nil
          return
        }
        if let s = String(decoding: data, as: UTF8.self).split(separator: "\n").last, let n = Int(s)
        {
          progress(n)
        }
      }
    }
    if verify != nil { process.standardInput = input }
    try lock.withLock {
      if cancelled { throw CancellationError() }
      try process.run()
    }
    if let verify {
      defer { try? input.fileHandleForWriting.close() }
      try input.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(verify))
    }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw ScanError(
        "Scan interrupted or location unavailable. Check folder permissions and try again.")
    }
    return try JSONDecoder().decode(Report.self, from: data)
  }
}

struct Notice: Identifiable {
  let id = UUID()
  let title, body: String
}

@MainActor final class Model: ObservableObject {
  @Published var page = Page.home
  @Published var folder = home.appendingPathComponent("Downloads")
  @Published var cloudMode = 1
  @Published var localOnly = true
  var evicting: Bool { page == .cloud && localOnly }
  var synced: Bool {
    page == .cloud
      || chosen.contains {
        Cloud.inside($0.path, Cloud.iCloud) || Cloud.inside($0.path, Cloud.providers)
      }
  }
  func locked(_ item: Item) -> Bool { item.locked || (evicting && item.kind != "Downloaded") }
  @Published var devScope = 0
  @Published var devAge = 0
  @Published var threshold = 50
  @Published var report: Report?
  @Published var scanning = false
  @Published var working = false
  @Published var visited = 0
  @Published var query = ""
  @Published var filter = "All"
  @Published var selected = Set<String>()
  @Published var notice: Notice?
  @Published var confirm = false
  @Published var showAbout = false
  @Published var relatedApp: Item?
  @Published var related: [Item] = []
  @Published var loadingRelated = false
  @Published var lastScan = UserDefaults.standard.object(forKey: "lastScan") as? Date
  private var worker: Worker?
  private var relatedWorker: Worker?
  var items: [Item] { report?.items ?? [] }
  var filtered: [Item] {
    let age = page == .developer ? devAge : 0
    if filter == "All" && query.isEmpty && age == 0 { return items }
    let cutoff = Int64(Date().timeIntervalSince1970) - Int64(age) * 86400
    let matches = items.filter {
      (age == 0 || $0.modified < cutoff) && (filter == "All" || $0.kind == filter)
        && (query.isEmpty || $0.path.localizedCaseInsensitiveContains(query))
    }
    if page == .duplicates || (page == .cloud && cloudMode == 2) {
      let groups = Set(matches.compactMap(\.group))
      return items.filter { groups.contains($0.group ?? "") }
    }
    return matches
  }
  var chosen: [Item] { (items + related).filter { selected.contains($0.id) } }
  func go(_ next: Page) {
    guard !working else { return }
    clear()
    page = next
    folder = next == .space ? home : home.appendingPathComponent("Downloads")
    if next == .developer {
      devScope = 0
      let projects = home.appendingPathComponent("Projects")
      folder = FileManager.default.fileExists(atPath: projects.path) ? projects : home
    }
    if next == .cloud {
      folder = Cloud.iCloud
      localOnly = true
      cloudMode = 1
    }
    if [.apps, .startup, .cleanup, .smart].contains(next) { scan() }
  }
  func clear() {
    worker?.cancel()
    worker = nil
    scanning = false
    report = nil
    query = ""
    filter = "All"
    visited = 0
    resetSelection()
  }
  func resetSelection() {
    selected.removeAll()
    relatedWorker?.cancel()
    relatedWorker = nil
    relatedApp = nil
    related = []
    loadingRelated = false
  }
  func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = folder
    panel.prompt = "Choose Folder"
    if panel.runModal() == .OK, let url = panel.url {
      clear()
      let path = url.resolvingSymlinksInPath()
      if page == .cloud {
        guard Cloud.roots.contains(where: { Cloud.inside(path.path, $0) }) else {
          notice = Notice(
            title: "Choose a synced folder",
            body: "Select a folder inside iCloud Drive or a drive under ~/Library/CloudStorage.")
          return
        }
        localOnly = Cloud.inside(path.path, Cloud.iCloud)
      }
      folder = path
    }
  }
  func scan() {
    clear()
    let task = Worker()
    worker = task
    scanning = true
    var args = [page.command]
    if page.folder { args.append(folder.path) }
    if page == .developer && devScope == 1 { args = ["models"] }
    if page == .large { args.append(String(threshold * 1_000_000)) }
    if page == .cloud {
      if cloudMode == 2 { args[0] = "cloud-duplicates" }
      if cloudMode == 1 { args.append("50000000") }
    }
    let command = args
    Task {
      do {
        let result = try await Task.detached(priority: .utility) {
          try task.run(command) { count in
            Task { @MainActor in if self.worker === task { self.visited = count } }
          }
        }.value
        guard worker === task else { return }
        report = result
        if page == .smart {
          lastScan = Date()
          UserDefaults.standard.set(lastScan, forKey: "lastScan")
        }
      } catch {
        guard worker === task else { return }
        notice = Notice(title: "Couldn’t complete scan", body: error.localizedDescription)
      }
      worker = nil
      scanning = false
    }
  }
  func toggle(_ item: Item) {
    if selected.contains(item.id) {
      if item.kind == "Applications" { resetSelection() } else { selected.remove(item.id) }
      return
    }
    guard !locked(item) else { return }
    if let group = item.group,
      !items.contains(where: { $0.group == group && $0.id != item.id && !selected.contains($0.id) })
    {
      notice = Notice(title: "Keep one copy", body: "Uncheck a different copy first.")
      return
    }
    if item.kind == "Applications" {
      resetSelection()
      relatedApp = item
      if let id = item.appID {
        let task = Worker()
        relatedWorker = task
        loadingRelated = true
        Task {
          let res = try? await Task.detached { try task.run(["related", id]) }.value
          guard relatedWorker === task else { return }
          related = res?.items ?? []
          loadingRelated = false
        }
      }
    }
    selected.insert(item.id)
  }
  func selectCopies() {
    var kept = Set<String>()
    var next = selected
    for item in filtered {
      guard let group = item.group else { continue }
      if kept.insert(group).inserted {
        next.remove(item.id)
      } else if !locked(item) {
        next.insert(item.id)
      }
    }
    selected = next
  }
  func trash() {
    confirm = false
    let targets = chosen
    let groups = Set(targets.compactMap(\.group))
    let retained = items.filter { !selected.contains($0.id) && groups.contains($0.group ?? "") }
    guard !targets.isEmpty, !working, page.review, targets.allSatisfy({ !locked($0) }),
      Set(retained.compactMap(\.group)) == groups
    else { return }
    if let id = relatedApp?.appID,
      !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    {
      notice = Notice(
        title: "App is running", body: "Quit it before moving it or its files to Trash.")
      return
    }
    working = true
    if evicting {
      Task {
        do {
          let skipped = try await Task.detached { try Cloud.evict(targets) }.value
          notice = Notice(
            title: "Removed \(targets.count-skipped.count) of \(targets.count) local downloads",
            body: "Files stay in iCloud. Unsynced or unavailable items were skipped.\n"
              + skipped.prefix(5).joined(separator: "\n"))
          clear()
        } catch { notice = Notice(title: "Nothing removed", body: error.localizedDescription) }
        working = false
      }
      return
    }
    let wasSynced = synced
    Task {
      do {
        let failures = try await Task.detached { try Self.move(targets, keeping: retained) }.value
        let count = targets.count - failures.count
        notice = Notice(
          title: "Moved \(count) of \(targets.count) to Trash",
          body: failures.isEmpty
            ? (wasSynced
              ? "Check your cloud provider for sync status and recovery options."
              : "You can restore items from Trash. Space is freed when you empty it.")
            : "Couldn’t move these items. Check permissions.\n"
              + failures.prefix(6).joined(separator: "\n"))
        clear()
      } catch {
        notice = Notice(title: "Nothing moved", body: error.localizedDescription)
      }
      working = false
    }
  }
  nonisolated static func move(
    _ targets: [Item], keeping: [Item],
    sendToTrash: (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) throws -> [String] {
    // Check every snapshot, including the retained duplicate, before the first move.
    let batch = targets + keeping
    let verified = try Worker().run(["verify"], verify: batch)
    guard verified.items.count == batch.count else {
      throw ScanError("An item changed or became inaccessible. Scan again before cleaning.")
    }
    var failed = [String]()
    let keepers = Dictionary(grouping: keeping, by: { $0.group ?? "" })
    for item in targets {
      do {
        guard item.unchanged else { throw ScanError("Target changed") }
        if let group = item.group {
          guard keepers[group]?.contains(where: { $0.unchanged }) == true else {
            throw ScanError("Retained copy changed")
          }
        }
        try sendToTrash(item.url)
      } catch {
        // Do not remove associated data when the application itself could not be moved.
        if item.kind == "Applications" { return targets.map(\.path) }
        failed.append(item.path)
      }
    }
    return failed
  }
}
