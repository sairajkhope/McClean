import CoreServices
import SwiftUI

// Keep this scan separate from ordinary cache cleanup. Mail and Trash access
// can prompt for permissions, so only touch a source after an explicit scan.
enum DeepInventory {
  enum Scope: String, CaseIterable, Sendable {
    case leftovers = "App leftovers"
    case caches = "App caches"
    case mail = "Mail downloads"
    case trash = "Trash"
    var note: String {
      switch self {
      case .leftovers:
        "Find matching identifiers in multiple Library folders. Check for shared data or apps on disconnected disks."
      case .caches:
        "Review selected app caches inside Application Support. Quit the app before cleanup."
      case .mail:
        "Inspect downloaded attachment folders in Finder. Mail messages and mailboxes stay untouched."
      case .trash:
        "Inspect this user’s local Trash. Use Finder to put items back or manage Trash."
      }
    }
  }

  enum Kind: String, Sendable {
    case cache = "Caches"
    case log = "Logs"
    case support = "Application Support"
    case settings = "Preferences"
    case state = "Saved Application State"
    case appCache = "App cache"
    case mail = "Mail download"
    case trash = "Trash"

    var suffix: String {
      switch self {
      case .settings: ".plist"
      case .state: ".savedState"
      default: ""
      }
    }
    var reviewable: Bool { self == .cache || self == .log || self == .appCache }
  }

  struct Location: Sendable {
    let url: URL
    let kind: Kind
    let owner: String?
    var request: Item {
      Item(
        path: url.path, kind: "Storage", token: "", identity: "", bytes: 0,
        modified: 0, directory: false, complete: false, group: nil)
    }
  }
  struct Row: Identifiable, Sendable {
    let location: Location
    let item: Item
    var id: String { item.path }
    var title: String {
      if location.kind == .appCache {
        return location.url.deletingLastPathComponent().lastPathComponent + " · " + item.name
      }
      return location.owner ?? item.name
    }
  }
  struct Plan: Sendable {
    var locations = [Location]()
    var skipped = 0
    var limited = false
    var missingIndex = false
  }
  struct Findings: Sendable {
    var rows: [Row]
    let note: String
    let missingIndex: Bool
  }

  // Never treat an identifier alone as proof of ownership. Prefer extra
  // false negatives to matching system settings or similarly named folders.
  static func identifier(_ name: String, kind: Kind) -> String? {
    guard name.hasSuffix(kind.suffix) else { return nil }
    let id = String(name.dropLast(kind.suffix.count))
    let key = id.lowercased()
    guard id.utf8.count <= 180,
      id.wholeMatch(of: #/[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9_-]*){2,}/#) != nil,
      !["com.apple.", "group.", "org.mcclean."].contains(
        where: key.hasPrefix)
    else { return nil }
    return id
  }

  static func associated(_ identifier: String, with ids: Set<String>) -> Bool {
    let id = identifier.lowercased()
    return ids.contains(id)
      || ids.contains {
        id.hasPrefix($0 + ".") || $0.hasPrefix(id + ".")
      }
  }

  // Build the namespace lookup once for large Spotlight inventories. Match
  // identifier components at dot boundaries, never arbitrary string prefixes.
  struct AppIndex {
    let ids: Set<String>
    private let prefixes: Set<String>

    init(_ identifiers: Set<String>) {
      ids = Set(identifiers.map { $0.lowercased() })
      var parents = Set<String>()
      for id in ids {
        for separator in id.indices where id[separator] == "." {
          parents.insert(String(id[..<separator]))
        }
      }
      prefixes = parents
    }

    func contains(_ identifier: String) -> Bool {
      let id = identifier.lowercased()
      if ids.contains(id) || prefixes.contains(id) { return true }
      return id.indices.contains { id[$0] == "." && ids.contains(String(id[..<$0])) }
    }
  }

  // Ask Spotlight only for distinct application identifiers. No content search
  // or persistent query. Missing index data disables leftover cleanup.
  static func indexedIDs() -> Set<String>? {
    let key = kMDItemCFBundleIdentifier as CFString
    let predicate = #"kMDItemContentType == "com.apple.application-bundle""#
    guard let query = MDQueryCreate(nil, predicate as CFString, [key] as CFArray, nil),
      MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)),
      let values = MDQueryCopyValuesOfAttribute(query, key) as? [String], !values.isEmpty
    else { return nil }
    return Set(values.map { $0.lowercased() })
  }

  static func installedIDs(in roots: [URL]) throws -> Set<String> {
    var ids = Set<String>()
    for root in roots {
      try Task.checkCancellation()
      guard
        let apps = try? FileManager.default.contentsOfDirectory(
          at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
      else { continue }
      for app in apps where app.pathExtension.lowercased() == "app" {
        try Task.checkCancellation()
        guard let data = try? Rollback.metadata(app),
          let info = try? PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any],
          let id = info["CFBundleIdentifier"] as? String
        else { continue }
        ids.insert(id.lowercased())
      }
    }
    return ids
  }

  private static var appRoots: [URL] {
    [
      URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
      URL(fileURLWithPath: "/System/Applications"),
    ]
  }

  static let apps = [
    "Code": "com.microsoft.VSCode", "Cursor": "com.todesktop.230313mzl4w4u92",
    "Slack": "com.tinyspeck.slackmacgap", "discord": "com.hnc.Discord",
    "Claude": "com.anthropic.claudefordesktop", "Notion": "notion.id",
  ]
  static let cacheNames = [
    "Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache",
  ]
  static let limit = 1024

  static func discover(
    _ scope: Scope, at base: URL, known: Set<String> = [],
    indexed: Set<String>? = [], registered: (String) -> Bool = { _ in false }
  ) throws -> Plan {
    var plan = Plan()
    let library = base.appendingPathComponent("Library")
    // Enumerate only direct children. Rust handles the bounded batch of
    // size measurements and issues a fresh verification token for each.
    func children(_ root: URL, visit: (URL) -> Void) throws {
      try Task.checkCancellation()
      var meta = stat()
      if lstat(root.path, &meta) != 0 {
        if errno != ENOENT { plan.skipped += 1 }
        return
      }
      guard meta.st_mode & S_IFMT == S_IFDIR, Background.physicalPath(root) == root.path,
        let files = FileManager.default.enumerator(
          at: root, includingPropertiesForKeys: nil,
          options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles],
          errorHandler: { _, _ in
            plan.skipped += 1
            return true
          })
      else {
        plan.skipped += 1
        return
      }
      var count = 0
      for case let url as URL in files {
        try Task.checkCancellation()
        count += 1
        if count > 4096 {
          plan.limited = true
          break
        }
        guard lstat(url.path, &meta) == 0,
          meta.st_mode & S_IFMT == S_IFDIR
            || (meta.st_mode & S_IFMT == S_IFREG && meta.st_nlink == 1),
          meta.st_uid == getuid()
        else {
          plan.skipped += 1
          continue
        }
        visit(url)
      }
    }
    func append(_ location: Location) {
      if plan.locations.count < limit {
        plan.locations.append(location)
      } else {
        plan.limited = true
      }
    }
    switch scope {
    case .mail, .trash:
      let roots =
        scope == .mail
        ? [
          "Library/Containers/com.apple.mail/Data/Library/Mail Downloads", "Library/Mail Downloads",
        ]
        : [".Trash"]
      for root in roots {
        try children(base.appendingPathComponent(root)) {
          append(Location(url: $0, kind: scope == .mail ? .mail : .trash, owner: nil))
        }
      }
    case .caches:
      for (app, owner) in apps {
        let root = library.appendingPathComponent("Application Support").appendingPathComponent(app)
        try children(root) { path in
          if cacheNames.contains(path.lastPathComponent) {
            append(Location(url: path, kind: .appCache, owner: owner))
          }
        }
      }
    case .leftovers:
      plan.missingIndex = indexed == nil
      let protected = AppIndex(known.union(indexed ?? []))
      var candidates = [String: [Location]]()
      for kind: Kind in [.settings, .state, .cache, .log, .support] {
        try children(library.appendingPathComponent(kind.rawValue)) { url in
          guard let id = identifier(url.lastPathComponent, kind: kind) else { return }
          candidates[id, default: []].append(Location(url: url, kind: kind, owner: id))
        }
      }
      for (id, entries) in candidates {
        try Task.checkCancellation()
        guard entries.count > 1,
          entries.contains(where: { $0.kind == .settings || $0.kind == .state }),
          !protected.contains(id), !registered(id)
        else { continue }
        entries.forEach(append)
      }
    }
    return plan
  }

  static func scan(_ scope: Scope, running: Set<String>, worker: Worker) throws -> Findings {
    let leftovers = scope == .leftovers
    let installed = leftovers ? try installedIDs(in: appRoots) : []
    let plan = try discover(
      scope, at: home, known: installed.union(running),
      indexed: leftovers ? indexedIDs() : [],
      registered: {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
      })
    try Task.checkCancellation()
    let report =
      plan.locations.isEmpty
      ? nil : try worker.run(["measure-paths"], verify: plan.locations.map(\.request))
    let byPath = Dictionary(
      plan.locations.map { ($0.url.path, $0) }, uniquingKeysWith: { a, _ in a })
    let rows = (report?.items ?? []).compactMap { item -> Row? in
      guard let location = byPath[item.path] else { return nil }
      return Row(location: location, item: item)
    }
    var notes = ["\(plan.skipped + (report?.skipped ?? 0)) skipped"]
    if plan.limited { notes.append("Partial inventory · limit reached") }
    if plan.missingIndex { notes.append("Spotlight unavailable · Finder review only") }
    if leftovers && !plan.missingIndex {
      notes.append("Compared with installed, running and indexed apps")
    }
    return Findings(
      rows: rows, note: notes.joined(separator: " · "), missingIndex: plan.missingIndex)
  }

  static func eligible(
    _ row: Row, at base: URL, exclusions: CleanupExclusions,
    running: Set<String>, missingIndex: Bool
  ) -> Bool {
    let location = row.location
    guard let id = location.owner, location.kind.reviewable,
      row.item.path == location.url.path, !row.item.locked, !exclusions.blocks(row.id),
      !associated(id, with: running)
    else { return false }
    let parent = location.url.deletingLastPathComponent()
    if location.kind == .appCache {
      return parent.deletingLastPathComponent().path
        == base.appendingPathComponent("Library/Application Support").path
        && apps[parent.lastPathComponent] == id
        && cacheNames.contains(location.url.lastPathComponent)
        && row.item.directory
    }
    return !missingIndex
      && parent.path == base.appendingPathComponent("Library/" + location.kind.rawValue).path
      && identifier(location.url.lastPathComponent, kind: location.kind) == id
  }

  static func hasEvidence(for id: String, at base: URL) -> Bool {
    [Kind.settings, .state].contains { kind in
      let path = base.appendingPathComponent("Library/" + kind.rawValue)
        .appendingPathComponent(id + kind.suffix)
      var info = stat()
      return lstat(path.path, &info) == 0 && info.st_uid == getuid()
        && info.st_mode & S_IFMT == (kind == .settings ? S_IFREG : S_IFDIR)
        && Background.physicalPath(path) == path.path
    }
  }

  static func remove(_ row: Row, exclusions: CleanupExclusions) throws {
    guard let id = row.location.owner, Background.physicalPath(row.location.url) == row.id,
      eligible(row, at: home, exclusions: exclusions, running: [], missingIndex: false)
    else { throw ToolError("This item is no longer eligible. Scan again.") }
    if row.location.kind != .appCache {
      guard hasEvidence(for: id, at: home), let indexed = indexedIDs(),
        !associated(id, with: indexed), !associated(id, with: try installedIDs(in: appRoots)),
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) == nil
      else {
        throw ToolError("Couldn’t confirm this location is still a potential leftover. Scan again.")
      }
    }
    let failed = try Model.move([row.item], keeping: []) { url in
      var info = stat()
      guard lstat(row.id, &info) == 0, info.st_uid == getuid(),
        row.item.directory || info.st_nlink == 1,
        !associated(id, with: runningIDs()), row.item.unchanged
      else { throw ToolError("The app is running or this item has changed.") }
      try FileManager.default.trashItem(at: url, resultingItemURL: nil)
    }
    if !failed.isEmpty {
      throw ToolError(
        "Couldn’t move this item. Check app ownership, running apps and permissions, then scan again."
      )
    }
  }

  static func runningIDs() -> Set<String> {
    Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
  }
}

struct DeepCleanup: View {
  @EnvironmentObject private var model: Model
  let orphans: Bool
  @State private var selected = DeepInventory.Scope.caches
  @State private var query = ""
  @State private var findings: DeepInventory.Findings?
  @State private var worker: Worker?
  @State private var active: Task<DeepInventory.Findings, Error>?
  @State private var pending: DeepInventory.Row?
  @State private var running = Set<String>()
  @State private var message = ""

  private var scope: DeepInventory.Scope { orphans ? .leftovers : selected }
  private var busy: Bool { worker != nil }

  private func cancel() {
    active?.cancel()
    worker?.cancel()
    worker = nil
    active = nil
  }

  private func start() {
    guard !busy && !model.working && !model.scanning else { return }
    let request = Worker()
    worker = request
    message = ""
    let target = scope
    let apps: Set<String> = orphans || target == .caches ? DeepInventory.runningIDs() : []
    let task = Task.detached(priority: .utility) {
      try DeepInventory.scan(target, running: apps, worker: request)
    }
    active = task
    Task {
      let result = await task.result
      guard worker === request else { return }
      worker = nil
      active = nil
      switch result {
      case .success(let report):
        running = apps
        findings = report
      case .failure(let error):
        message = error.localizedDescription
      }
    }
  }

  private func allowed(_ row: DeepInventory.Row) -> Bool {
    !model.locked(row.item)
      && DeepInventory.eligible(
        row, at: home, exclusions: model.exclusions,
        running: running, missingIndex: findings?.missingIndex ?? true)
  }

  private func move(_ row: DeepInventory.Row) {
    pending = nil
    guard !busy, !model.working, !model.scanning, model.page == (orphans ? .apps : .cleanup),
      findings?.rows.contains(where: { $0.id == row.id && $0.item.token == row.item.token })
        == true,
      allowed(row)
    else { return }
    let exclusions = model.exclusions
    model.working = true
    Task {
      defer { model.working = false }
      do {
        try await Task.detached(priority: .userInitiated) {
          try DeepInventory.remove(row, exclusions: exclusions)
        }.value
        findings?.rows.removeAll { $0.id == row.id }
        message = "Moved \(row.item.name) to Trash."
      } catch {
        model.notice = Notice(title: "Nothing moved", body: error.localizedDescription)
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        if !orphans {
          Picker("Inspect", selection: $selected) {
            ForEach(DeepInventory.Scope.allCases.filter { $0 != .leftovers }, id: \.self) {
              Text($0.rawValue).tag($0)
            }
          }.pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        Spacer()
        if orphans || scope == .caches { ExclusionButton() }
        if busy {
          Button("Cancel", action: cancel).buttonStyle(.bordered).keyboardShortcut(.cancelAction)
        } else {
          Button(action: start) {
            Label(
              findings == nil ? "Scan" : "Rescan",
              systemImage: findings == nil ? "viewfinder" : "arrow.clockwise")
          }.buttonStyle(ActionStyle()).keyboardShortcut("r", modifiers: .command)
            .disabled(model.scanning)
        }
      }
      Text(scope.note).font(.system(size: 13)).foregroundStyle(Color.muted)
        .fixedSize(horizontal: false, vertical: true)
      if busy {
        WorkflowState(
          symbol: "viewfinder", title: "Checking \(scope.rawValue.lowercased())…",
          detail: "Reading local file metadata", loading: true)
      } else if let findings {
        results(findings)
      } else {
        WorkflowState(
          symbol: orphans ? "app.dashed" : "folder",
          title: "Ready to scan \(scope.rawValue.lowercased())",
          detail: orphans
            ? "Only caches and logs can be selected for cleanup."
            : "Only this category is inspected. macOS may ask for folder access.")
      }
      if !message.isEmpty {
        Text(message).font(.caption).foregroundStyle(Color.sea).lineLimit(2)
      }
    }
    .onChange(of: scope) {
      cancel()
      findings = nil
      message = ""
      query = ""
    }
    .onDisappear { cancel() }
    .sheet(item: $pending) { row in
      VStack(alignment: .leading, spacing: 14) {
        Text("Move to Trash?").sectionTitle()
        Text(row.item.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .padding(12).frame(maxWidth: .infinity, alignment: .leading).panel()
        Text("\(size(row.item.bytes)) · \(row.location.kind.rawValue)")
          .fontWeight(.semibold)
        Text(
          orphans
            ? "No matching app was found. Other apps or external installations may still use this data. Check the folder in Finder first."
            : "This moves the entire cache, including any offline content. Quit the app first."
        )
        .foregroundStyle(Color.caution).fixedSize(horizontal: false, vertical: true)
        HStack {
          RevealButton(url: row.item.url)
          Spacer()
          Button("Cancel") { pending = nil }.keyboardShortcut(.cancelAction)
          Button("Move to Trash") { move(row) }.buttonStyle(ActionStyle(color: .destructive))
            .disabled(!allowed(row))
        }
      }.padding(24).frame(width: 480).sheetSurface()
    }
  }

  private func results(_ report: DeepInventory.Findings) -> some View {
    let rows =
      query.isEmpty
      ? report.rows
      : report.rows.filter {
        $0.item.path.localizedStandardContains(query)
          || $0.location.kind.rawValue.localizedStandardContains(query)
      }
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(size(rows.reduce(0) { $0 + $1.item.bytes })).sectionTitle().monospacedDigit()
        Text("·  \(rows.count.formatted()) shown").foregroundStyle(Color.muted)
        Spacer()
        SearchBox(prompt: "Search paths or types", query: $query).frame(width: 190)
      }
      if rows.isEmpty {
        WorkflowState(
          symbol: "magnifyingglass",
          title: query.isEmpty ? "No items to show" : "No matching items",
          detail: query.isEmpty ? "Only accessible locations are included." : "Try another search.")
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows) { row in
              entry(row)
              Divider()
            }
          }
        }.listSurface()
      }
      Text(report.note).foregroundStyle(Color.muted).font(.caption)
    }
  }

  private func entry(_ row: DeepInventory.Row) -> some View {
    HStack(spacing: 10) {
      Image(systemName: row.item.directory ? "folder.fill" : "doc")
        .foregroundStyle(Color.sea).frame(width: 23)
      VStack(alignment: .leading, spacing: 4) {
        Text(row.title).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
        Text(shortPath(row.id)).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.muted)
          .font(.caption)
      }.help(row.id)
      Spacer(minLength: 4)
      if orphans { Text(row.location.kind.rawValue).foregroundStyle(Color.muted).font(.caption) }
      Text(size(row.item.bytes)).monospacedDigit().fontWeight(.medium).fixedSize()
      if row.location.kind.reviewable {
        if allowed(row) {
          Button("Review…") { pending = row }.buttonStyle(.bordered)
        } else {
          Image(systemName: "lock.fill").foregroundStyle(Color.caution)
            .help("Check exclusions and quit any affected app, then scan again.")
        }
      }
      RevealButton(url: row.item.url)
    }.padding(.horizontal, 14).frame(height: 58)
      .contextMenu {
        Button("Reveal in Finder") {
          NSWorkspace.shared.activateFileViewerSelecting([row.item.url])
        }
        if row.location.kind.reviewable && !model.exclusions.blocks(row.id) {
          Button("Exclude from Cleanup") { model.exclude([row.id]) }
        }
      }
  }
}
