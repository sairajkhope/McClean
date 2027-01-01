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
      "Review generated folders by project. Stop active builds and check for custom files first."
    case .cloud:
      "Review synced files and local duplicates. Online-only sizes count toward cloud storage."
    case .malware: "Check files up to 256 MiB and supported archives with local XProtect rules."
    case .cleanup:
      "Review user caches, logs, Xcode builds and device symbols. Quit affected apps first."
    case .large: "Find files over a size limit. Older files were last modified over 180 days ago."
    case .duplicates: "Find identical files by content. One copy per group is always kept."
    case .apps: "Select an app to review matching Library files. Quit the app before removal."
    case .space: "Open a folder in List or select a tile in Map to inspect it."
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
  var appID: String?
  var reusable: Bool? = nil
  func readAppID() -> String? {
    guard kind == "Applications",
      let data = try? Rollback.metadata(url),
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
  private static let ownPath = Bundle.main.bundleURL.path
  var locked: Bool {
    if !complete || path == Self.ownPath { return true }
    guard kind == "Applications", let identifier = appID else { return false }
    return identifier == Bundle.main.bundleIdentifier
  }
}

struct Report: Codable, Sendable {
  var items: [Item]
  let skipped, visited, millis: Int
  let signatures: Int?
  var reused: Int? = nil
}

struct ScanError: LocalizedError {
  let errorDescription: String?
  let changed: Set<String>
  init(_ s: String, changed: Set<String> = []) {
    errorDescription = s
    self.changed = changed
  }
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
      throw ScanError("Missing scanner. Rebuild Lightning McClean.")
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
    var result = try JSONDecoder().decode(Report.self, from: data)
    if args.first == "apps" {
      for index in result.items.indices {
        if lock.withLock({ cancelled }) { throw CancellationError() }
        result.items[index].appID = result.items[index].readAppID()
      }
    }
    return result
  }
}

struct Notice: Identifiable {
  let id = UUID()
  let title, body: String
}

// Derived data is reused across checkbox changes and SwiftUI redraws.
struct ReviewIndex {
  let rows: [Item]
  let bytes: Int64
  let groups: [String: Int]
  let visibleIDs: Set<String>?
  let selectable: Set<String>
  init(_ rows: [Item], narrowed: Bool, selectable: Set<String>) {
    self.selectable = selectable
    self.rows = rows
    bytes = rows.total
    visibleIDs = narrowed ? Set(rows.map(\.id)) : nil
    var numbers = [String: Int]()
    for row in rows {
      if let group = row.group, numbers[group] == nil { numbers[group] = numbers.count + 1 }
    }
    groups = numbers
  }
}

@MainActor final class Model: ObservableObject {
  private let spaceIndex = SpaceIndex()
  @Published var smart = SmartPlan()
  @Published var includeUpdateCheck = false
  var smartTask: Task<Void, Never>?
  weak var updateService: UpdateModel?
  var reviewPage: Page { page == .smart ? smart.detail ?? .smart : page }
  @Published var page = Page.home { didSet { reviewCache = nil } }
  @Published var folder = home.appendingPathComponent("Downloads")
  @Published var drives = [URL]()
  @Published var loadingDrives = false
  var driveUnavailable: Bool { page == .cloud && (loadingDrives || drives.isEmpty) }
  @Published var cloudMode = 1 { didSet { reviewCache = nil } }
  @Published var localOnly = true
  var evicting: Bool { page == .cloud && localOnly }
  var synced: Bool {
    page == .cloud
      || chosen.contains {
        Cloud.inside($0.path, Cloud.iCloud) || Cloud.inside($0.path, Cloud.providers)
      }
  }
  let exclusionDefaults: UserDefaults
  @Published var showExclusions = false
  @Published private(set) var exclusions: CleanupExclusions

  init(exclusionDefaults: UserDefaults = .standard) {
    self.exclusionDefaults = exclusionDefaults
    exclusions = CleanupExclusions(
      exclusionDefaults.stringArray(
        forKey: CleanupExclusions.preference) ?? [])
  }

  func exclude(_ paths: [String]) { updateExclusions(exclusions.paths + paths) }

  func removeExclusion(_ path: String) {
    updateExclusions(exclusions.paths.filter { $0 != path })
  }

  private func updateExclusions(_ paths: [String]) {
    guard !working, !confirm, !scanning else { return }
    let next = CleanupExclusions(paths)
    guard next.paths != exclusions.paths else { return }
    exclusionDefaults.set(next.paths, forKey: CleanupExclusions.preference)
    exclusions = next
    reviewCache = nil
    if let app = relatedApp, next.blocks(app.path) {
      resetSelection()
    } else if !selected.isEmpty {
      selected = selected.filter { !next.blocks($0) }
    }
  }

  private static let held = CleanupExclusions([
    Background.support.appendingPathComponent("Quarantine").path
  ])
  func locked(_ item: Item) -> Bool {
    stale.contains(item.id) || item.locked || (evicting && item.kind != "Downloaded")
      || exclusions.blocks(item.path) || Self.held.blocks(item.path)
  }
  @Published private(set) var devScope = 0
  private struct ScopeSnapshot {
    let report: Report
    let query, filter: String
    let age: Int
    let stale: Set<String>
    let receipt: String?
  }
  // At most the other Developer tab. Drop it when leaving or changing workspace.
  private var savedScopes: [Int: ScopeSnapshot] = [:]
  func changeScope(_ scope: Int) {
    guard page == .developer, scope != devScope, !working, !confirm else { return }
    if let report, devScope < 2 {
      savedScopes[devScope] = ScopeSnapshot(
        report: report, query: query, filter: filter,
        age: devAge, stale: stale, receipt: receipt)
    }
    resetReport()
    devScope = scope
    if let prior = savedScopes.removeValue(forKey: scope) {
      report = prior.report
      query = prior.query
      filter = prior.filter
      devAge = prior.age
      stale = prior.stale
      receipt = prior.receipt
    }
  }
  @Published var devAge = 0 { didSet { reviewCache = nil } }
  @Published var threshold = 50 { didSet { reviewCache = nil } }
  private var scannedMinimum: Int?
  private var pendingMinimum: Int?
  func setThreshold(_ value: Int) {
    guard page == .large, !scanning, !working, value != threshold else { return }
    let prior = threshold
    threshold = value
    guard report != nil, let scannedMinimum, value < scannedMinimum else { return }
    scan()
    pendingMinimum = prior
  }

  // Retain only bounded, read-only Space Explorer results. A failed drill-down
  // leaves the original report and its search intact.
  private struct Location {
    let folder: URL
    let report: Report
    let query: String
  }
  private var trail = [Location]()
  private var destination: URL?
  var canGoBack: Bool { !trail.isEmpty }
  var scanFolder: URL { destination ?? folder }
  var showingSnapshot = false
  func explore(_ url: URL) {
    guard page == .space, !scanning, !working, url.path != folder.path else { return }
    if url.path == trail.last?.folder.path {
      back()
      return
    }
    scan(opening: url)
  }
  func back() {
    guard page == .space, !scanning, let previous = trail.popLast() else { return }
    folder = previous.folder
    showingSnapshot = true
    report = previous.report
    query = previous.query
  }
  private func commitLocation() {
    if let destination {
      if let report, report.items.count <= 5000 {
        trail.append(Location(folder: folder, report: report, query: query))
        if trail.count > 8 { trail.removeFirst() }
      } else {
        trail.removeAll()
      }
      folder = destination
      self.destination = nil
      resetFilters()
    }
    showingSnapshot = false
  }
  @Published var report: Report? {
    didSet {
      reviewCache = nil
      search = ResultSearch()
      positions = [:]
      copies = [:]
      categories = []
      if let report {
        positions.reserveCapacity(report.items.count)
        var names = Set<String>()
        for (i, item) in report.items.enumerated() {
          positions[item.id] = i
          if let group = item.group { copies[group, default: []].append(item.id) }
          names.insert(item.kind)
        }
        categories = names.sorted()
      }
    }
  }
  private var copies = [String: [String]]()
  private var positions = [String: Int]()
  private(set) var categories = [String]()
  private var reviewCache: ReviewIndex?
  @Published var receipt: String?
  @Published private(set) var stale = Set<String>() { didSet { reviewCache = nil } }
  var review: ReviewIndex {
    if let reviewCache { return reviewCache }
    let rows = filtered
    let bulk = page == .developer || ([.smart, .cleanup].contains(reviewPage) && filter != "All")
    let ids = bulk ? Set(rows.lazy.filter { !self.locked($0) }.map(\.id)) : []
    let result = ReviewIndex(rows, narrowed: rows.count != items.count, selectable: ids)
    reviewCache = result
    return result
  }
  @Published var scanning = false
  @Published var working = false
  @Published var visited = 0
  private var search = ResultSearch()
  @Published var query = "" {
    didSet {
      reviewCache = nil
      if query.isEmpty { search = ResultSearch() }
    }
  }
  @Published var filter = "All" { didSet { reviewCache = nil } }
  @Published var selected = Set<String>()
  @Published var notice: Notice?
  @Published var confirm = false
  @Published var showAbout = false
  @Published var showTools = false
  @Published var relatedApp: Item?
  @Published var related: [Item] = []
  @Published var loadingRelated = false
  @Published var relatedError = ""
  @Published var lastScan = UserDefaults.standard.object(forKey: "lastScan") as? Date
  var worker: Worker?
  private var relatedWorker: Worker?
  var items: [Item] { report?.items ?? [] }
  var filtered: [Item] {
    let age = page == .developer ? devAge : 0
    let minimum = page == .large && threshold != scannedMinimum ? Int64(threshold) * 1_000_000 : 0
    if filter == "All" && query.isEmpty && age == 0 && minimum == 0 { return items }
    let cutoff = Int64(Date().timeIntervalSince1970) - Int64(age) * 86400
    let rows = items
    func eligible(_ row: Item) -> Bool {
      row.bytes >= minimum && (age == 0 || row.modified < cutoff)
        && (filter == "All" || row.kind == filter)
    }
    let matches =
      query.isEmpty
      ? rows.filter(eligible)
      : search.matching(rows, query).compactMap { eligible(rows[$0]) ? rows[$0] : nil }
    if reviewPage == .duplicates || (page == .cloud && cloudMode == 2) {
      let groups = Set(matches.compactMap(\.group))
      return items.filter { groups.contains($0.group ?? "") }
    }
    return matches
  }
  var chosen: [Item] {
    guard !selected.isEmpty else { return [] }
    // Small selections avoid walking the whole report. Keep application first.
    let main: [Item]
    if selected.count < items.count / 8 {
      let all = items
      main = selected.compactMap { positions[$0] }.sorted().map { all[$0] }
    } else {
      main = items.filter { selected.contains($0.id) }
    }
    return main + related.filter { selected.contains($0.id) }
  }
  func resetFilters() {
    query = ""
    filter = "All"
    devAge = 0
    if page == .large, let scannedMinimum { threshold = scannedMinimum }
  }
  func selectVisible() {
    guard [.developer, .cleanup, .smart].contains(reviewPage), !working, !scanning else { return }
    let eligible = review.selectable
    if eligible.isSubset(of: selected) {
      selected.subtract(eligible)
    } else {
      selected.formUnion(eligible)
    }
  }
  func go(_ next: Page) {
    guard !working, next != page else { return }
    clear()
    page = next
    folder = next == .space ? home : home.appendingPathComponent("Downloads")
    if next == .developer {
      devScope = 0
      let projects = home.appendingPathComponent("Projects")
      folder = FileManager.default.fileExists(atPath: projects.path) ? projects : home
    }
    if next == .cloud {
      drives = []
      folder = Cloud.iCloud
      localOnly = true
      cloudMode = 1
    }
    if [.apps, .startup, .cleanup, .smart].contains(next) { scan() }
  }
  private func cancelNavigation() {
    destination = nil
    if let pendingMinimum { threshold = pendingMinimum }
    pendingMinimum = nil
  }
  func cancelScan() {
    if smartTask != nil {
      if smart.active == .updates { updateService?.cancelCheck() }
      smartTask?.cancel()
      smartTask = nil
      smart.cancel()
    }
    if worker != nil && page == .space { spaceIndex.reset() }
    cancelNavigation()
    worker?.cancel()
    worker = nil
    scanning = false
    visited = 0
  }
  func clear() {
    spaceIndex.reset()
    trail.removeAll()
    showingSnapshot = false
    scannedMinimum = nil
    savedScopes.removeAll()
    resetReport()
    smart = SmartPlan()
  }
  private func resetReport() {
    cancelScan()
    report = nil
    stale.removeAll()
    receipt = nil
    resetFilters()
    resetSelection()
  }
  func resetSelection() {
    selected.removeAll()
    relatedWorker?.cancel()
    relatedWorker = nil
    relatedApp = nil
    related = []
    relatedError = ""
    loadingRelated = false
  }
  func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = folder
    panel.prompt = "Choose Folder"
    if panel.runModal() == .OK, let url = panel.url {
      guard let physical = Background.physicalPath(url) else {
        notice = Notice(title: "Folder unavailable", body: "Choose an accessible folder.")
        return
      }
      let path = URL(fileURLWithPath: physical, isDirectory: true)
      guard path.path != folder.path else { return }
      if page == .cloud {
        guard drives.contains(where: { Cloud.inside(path.path, $0) }) else {
          notice = Notice(
            title: "Choose a synced folder",
            body: "Select a folder inside iCloud Drive or a drive under ~/Library/CloudStorage.")
          return
        }
        localOnly = Cloud.inside(path.path, Cloud.iCloud)
      }
      clear()
      folder = path
    }
  }
  func scan(opening: URL? = nil, full: Bool = false) {
    guard !working, !confirm else { return }
    cancelScan()
    if page == .smart {
      stale.removeAll()
      startSmart()
      return
    }
    destination = opening
    let task = Worker()
    worker = task
    scanning = true
    var args = [page.command]
    if page.folder { args.append(scanFolder.path) }
    if page == .developer && devScope == 1 { args = ["models"] }
    if page == .large { args.append(String(threshold * 1_000_000)) }
    if page == .cloud {
      if cloudMode == 2 { args[0] = "cloud-duplicates" }
      if cloudMode == 1 { args.append("50000000") }
    }
    let command = args
    let location = scanFolder
    Task { [self] in
      do {
        guard worker === task else { return }
        let progress: @Sendable (Int) -> Void = { [weak self] count in
          Task { @MainActor in if self?.worker === task { self?.visited = count } }
        }
        let result: Report
        if page == .space {
          result = try await spaceIndex.scan(
            folder: location, worker: task, force: full, progress: progress
          ).report
        } else {
          result = try await Task.detached(priority: .utility) {
            try task.run(command, progress: progress)
          }.value
        }
        guard worker === task else { return }
        resetSelection()
        receipt = nil
        stale.removeAll()
        if page == .space { commitLocation() }
        if page == .large {
          scannedMinimum = threshold
          pendingMinimum = nil
        }
        report = result
        if !categories.contains(filter) { filter = "All" }
      } catch {
        guard worker === task else { return }
        cancelNavigation()
        notice = Notice(title: "Couldn’t complete scan", body: error.localizedDescription)
      }
      worker = nil
      scanning = false
    }
  }
  func toggle(_ item: Item) {
    guard !working, !scanning,
      positions[item.id] != nil || related.contains(where: { $0.id == item.id })
    else { return }
    if selected.contains(item.id) {
      if item.kind == "Applications" { resetSelection() } else { selected.remove(item.id) }
      return
    }
    guard !locked(item) else { return }
    if let group = item.group,
      copies[group]?.contains(where: { $0 != item.id && !selected.contains($0) }) != true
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
          if res == nil {
            relatedError =
              "Couldn’t check related data. Review the Library folder before uninstalling."
          }
          related = res?.items ?? []
          loadingRelated = false
        }
      } else {
        relatedError = "App identifier unavailable. Related files could not be checked."
      }
    }
    selected.insert(item.id)
  }
  func selectCopies() {
    // Respect a manually chosen keeper, even when it is not the first row.
    var next = selected
    var keepers = [String: String]()
    for item in review.rows {
      guard let group = item.group, !selected.contains(item.id) else { continue }
      if keepers[group] == nil || locked(item) { keepers[group] = item.id }
    }
    for item in review.rows {
      guard let group = item.group, let keeper = keepers[group],
        keeper != item.id, !locked(item)
      else { continue }
      next.insert(item.id)
    }
    selected = next
  }
  func trash(
    sendToTrash: @escaping @Sendable (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) {
    confirm = false
    let targets = chosen
    let groups = Set(targets.compactMap(\.group))
    let retained =
      groups.isEmpty
      ? [] : items.filter { !selected.contains($0.id) && groups.contains($0.group ?? "") }
    guard !targets.isEmpty, !working, !scanning, !loadingRelated, page.review,
      targets.allSatisfy({ !locked($0) }),
      Set(retained.compactMap(\.group)) == groups
    else { return }
    if let app = relatedApp,
      NSWorkspace.shared.runningApplications.contains(where: { running in
        running.bundleURL?.path == app.path
          || (app.appID != nil && running.bundleIdentifier == app.appID)
      })
    {
      notice = Notice(
        title: "App is running", body: "Quit it before moving it or its files to Trash.")
      return
    }
    receipt = nil
    working = true
    let local = evicting
    let cloud = synced
    Task {
      defer { working = false }
      do {
        let failures = try await Task.detached(priority: .userInitiated) {
          if local { return try Cloud.evict(targets) }
          return try Self.move(targets, keeping: retained, sendToTrash: sendToTrash)
        }.value
        finishCleanup(targets, failures: failures, local: local, cloud: cloud)
      } catch {
        if let changed = (error as? ScanError)?.changed, !changed.isEmpty {
          let groups = Set(
            (targets + retained).filter { changed.contains($0.id) }.compactMap(\.group))
          stale.formUnion(changed)
          if !groups.isEmpty {
            stale.formUnion(items.filter { groups.contains($0.group ?? "") }.map(\.id))
          }
          if relatedApp.map({ changed.contains($0.id) }) == true { resetSelection() }
          selected.subtract(stale)
        }
        notice = Notice(title: "Nothing removed", body: error.localizedDescription)
      }
    }
  }

  // Keep the snapshot for untouched paths. Every subsequent batch still goes through verify.
  func finishCleanup(_ targets: [Item], failures: [String], local: Bool, cloud: Bool) {
    guard var next = report else { return }
    let failed = Set(failures)
    let done = targets.filter { !failed.contains($0.id) }
    let removed = Set(done.map(\.id))
    if !removed.isEmpty {
      let affected = Set(done.compactMap(\.group))
      var counts = [String: Int]()
      if !affected.isEmpty {
        for item in next.items where !removed.contains(item.id) {
          if let group = item.group, affected.contains(group) { counts[group, default: 0] += 1 }
        }
      }
      next.items.removeAll { item in
        if removed.contains(item.id) { return true }
        // A single remaining copy no longer belongs in a duplicates report.
        if let group = item.group, affected.contains(group) { return counts[group, default: 0] < 2 }
        return false
      }
      report = next
      if page == .smart { smart.remove(removed) }
      if filter != "All" && !categories.contains(filter) { filter = "All" }
      if let app = relatedApp, removed.contains(app.id) { resetSelection() }
      selected = failed.filter { path in
        positions[path] != nil || related.contains(where: { $0.id == path })
      }
      let count = "\(done.count) \(done.count == 1 ? "item" : "items")"
      receipt =
        local
        ? "\(count) offloaded · Kept in iCloud"
        : cloud
          ? "\(count) moved to Trash · Check sync"
          : "\(count) moved to Trash · \(size(done.total))"
    }
    if !failures.isEmpty {
      let reason =
        local ? "Check iCloud sync and availability." : "Check permissions or rescan changed items."
      notice = Notice(
        title: "\(done.count) of \(targets.count) completed",
        body: reason + "\n" + failures.prefix(6).joined(separator: "\n"))
    }
  }
  nonisolated static func verify(_ batch: [Item]) throws {
    let verified = try Worker().run(["verify"], verify: batch)
    guard verified.items.count == batch.count else {
      let changed = Set(batch.map(\.id)).subtracting(verified.items.map(\.id))
      throw ScanError(
        "Changed or inaccessible items are locked. You can continue with other results or rescan to refresh.\n"
          + changed.sorted().prefix(5).joined(separator: "\n"), changed: changed)
    }
  }
  nonisolated static func move(
    _ targets: [Item], keeping: [Item],
    sendToTrash: (URL) throws -> Void
  ) throws -> [String] {
    // Check every snapshot, including the retained duplicate, before the first move.
    try verify(targets + keeping)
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
