import SwiftUI

extension Array where Element == Item {
  var total: Int64 { reduce(0) { $0 + $1.bytes } }
}
struct Results: View {
  @EnvironmentObject var model: Model
  var page: Page { model.page }
  @State private var extra = false
  private var hasModes: Bool { [.duplicates, .apps, .cleanup].contains(page) }
  private var standard: Bool { !extra && (page != .developer || model.devScope < 2) }
  private var modeNames: [String] {
    switch page {
    case .duplicates: ["Exact files", "Similar photos"]
    case .apps: ["Installed", "Leftovers"]
    default: ["Standard", "Deep cleanup"]
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(page.rawValue).heading()
        Spacer()
        if hasModes {
          Picker(
            "Mode",
            selection: Binding(
              get: { extra },
              set: { next in
                if next { model.cancelScan() }
                extra = next
                if !next && model.report == nil && page != .duplicates { model.scan() }
              })
          ) {
            Text(modeNames[0]).tag(false)
            Text(modeNames[1]).tag(true)
          }.labelsHidden().pickerStyle(.segmented).fixedSize()
        }
        if page.review && standard { ExclusionButton() }
        if page == .space && model.report != nil && !model.scanning {
          Button("Full Scan") { model.scan(full: true) }.buttonStyle(.bordered)
            .help("Check everything again without using saved folder sizes")
        }
        if model.scanning {
          Button("Cancel") { model.cancelScan() }.buttonStyle(.bordered).keyboardShortcut(
            .cancelAction)
        } else if standard {
          Button {
            model.scan()
          } label: {
            Label(
              model.report == nil ? "Scan" : "Rescan",
              systemImage: model.report == nil ? "viewfinder" : "arrow.clockwise")
          }.buttonStyle(ActionStyle()).keyboardShortcut("r", modifiers: .command).disabled(
            model.driveUnavailable)
        }
      }
      if page != .developer && !extra {
        Text(page.description).font(.system(size: 14)).foregroundStyle(Color.muted)
      }
      if page == .malware { ProtectionOptions() }
      if page == .cloud { CloudOptions() }
      if page == .developer {
        HStack {
          Picker("Scope", selection: Binding(get: { model.devScope }, set: model.changeScope)) {
            Text("Projects").tag(0)
            Text("AI models").tag(1)
            Text("Docker").tag(2)
            Text("Environments").tag(3)
          }.labelsHidden().pickerStyle(.segmented).fixedSize()

          Spacer()
          if model.devScope < 2 {
            Picker("Modified", selection: $model.devAge) {
              Text("Any time").tag(0)
              ForEach([30, 90, 180], id: \.self) { Text("Over \($0) days ago").tag($0) }
            }.fixedSize()
          }
        }
        if model.devScope == 1 {
          Text("Hugging Face and LM Studio · removing models may require another download.")
            .foregroundStyle(Color.muted)
        }
      }
      if !extra && page.folder && !model.driveUnavailable
        && (page != .developer || model.devScope == 0)
      {
        HStack {
          if page == .space && model.canGoBack {
            Button {
              model.back()
            } label: {
              Image(systemName: "chevron.left").frame(width: 24, height: 24)
            }
            .buttonStyle(TileStyle()).help("Back to previous results").accessibilityLabel(
              "Back to previous results"
            )
            .keyboardShortcut("[", modifiers: .command)
          }
          if page == .space && model.folder.path != "/" {
            Button {
              model.explore(model.folder.deletingLastPathComponent())
            } label: {
              Image(systemName: "arrow.up")
            }.help("Open parent folder").accessibilityLabel("Open parent folder")
          }
          Image(systemName: "folder.fill").foregroundStyle(Color.sea)
          Text(shortPath(model.scanFolder.path)).lineLimit(1).truncationMode(.middle).help(
            model.scanFolder.path)
          if model.showingSnapshot && !model.scanning {
            Text("Previous scan").font(.caption).foregroundStyle(Color.muted).help(
              "Rescan to include recent changes.")
          }
          Spacer()
          if page == .large {
            Picker(
              "At least", selection: Binding(get: { model.threshold }, set: model.setThreshold)
            ) {
              ForEach([10, 50, 100, 500, 1000, 5000], id: \.self) { n in
                Text(size(Int64(n) * 1_000_000)).tag(n)
              }
            }.frame(width: 155)
          }
          Button("Choose Folder…") { model.chooseFolder() }.buttonStyle(.bordered)
        }.padding(12).background(Color.wash, in: RoundedRectangle(cornerRadius: 10)).disabled(
          model.scanning)
      }
      if extra {
        if page == .duplicates { SimilarPhotos() } else { DeepCleanup(orphans: page == .apps) }
      } else if page == .developer && model.devScope == 3 {
        EnvironmentManager()
      } else if page == .developer && model.devScope == 2 {
        DockerView()
      } else if model.driveUnavailable {
        WorkflowState(
          symbol: "icloud", title: model.loadingDrives ? "Checking drives…" : "No synced drives",
          detail: model.loadingDrives
            ? "" : "Set up a drive in Finder and refresh, or browse a provider directly.",
          loading: model.loadingDrives
        )
        .fixedSize(horizontal: false, vertical: true).padding(.top, 60)
        if !model.loadingDrives {
          Button("Open Cloud Accounts") { model.go(.remote) }.buttonStyle(ActionStyle()).frame(
            maxWidth: .infinity)
        }
        Spacer()
      } else if model.scanning {
        WorkflowState(
          symbol: page.symbol, title: "Scanning…",
          detail: model.visited == 0
            ? "Checking files on this Mac" : "\(model.visited.formatted())+ entries checked",
          loading: true)
      } else if let report = model.report {
        Review(report: report)
      } else if page == .developer && model.devScope == 0 {
        ProjectGuide()
      } else {
        WorkflowState(
          symbol: page.symbol,
          title: page == .developer && model.devScope == 1
            ? "Ready to scan model caches"
            : page.folder ? "Ready to scan " + model.folder.lastPathComponent : "Ready to scan",
          detail: page == .duplicates
            ? "Files are compared locally using SHA-256." : "Scanning won’t change any files.")
      }
    }
  }
}

struct Review: View {
  @State private var showMap = false
  @EnvironmentObject var model: Model
  let report: Report
  var body: some View {
    let index = model.review
    let rows = index.rows
    let categories = model.categories
    let total = index.bytes
    let groupNumbers = index.groups
    VStack(spacing: 10) {
      HStack(spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          if model.page != .startup {
            Text(size(total)).font(.system(size: 21, weight: .semibold))
              .monospacedDigit()
          }
          Text(rows.count == 1 ? "1 item shown" : "\(rows.count.formatted()) items shown")
            .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.muted)
        }.fixedSize()
        Spacer(minLength: 0)
        if model.page == .space {
          Picker("View", selection: $showMap) {
            Label("List", systemImage: "list.bullet").tag(false)
            Label("Map", systemImage: "rectangle.3.group").tag(true)
          }.pickerStyle(.segmented).labelsHidden().frame(width: 128)
        }
        if !groupNumbers.isEmpty {
          Text(groupNumbers.count == 1 ? "1 group" : "\(groupNumbers.count) groups")
            .foregroundStyle(Color.muted)
          Button("Select extra copies") { model.selectCopies() }.buttonStyle(.bordered)
        }
        if !index.selectable.isEmpty {
          let all = index.selectable.isSubset(of: model.selected)
          Button(all ? "Deselect shown" : "Select shown") { model.selectVisible() }
            .buttonStyle(.bordered).help("Change only unlocked results matching these filters.")
        }
        if categories.count > 1 {
          Picker("Category", selection: $model.filter) {
            ForEach(["All"] + categories, id: \.self) {
              Text($0 == "All" ? "All types" : $0).tag($0)
            }
          }.labelsHidden().frame(width: 155)
        }
        SearchBox(prompt: "Search paths or types", query: $model.query).frame(width: 175)
      }
      if rows.isEmpty {
        VStack(spacing: 0) {
          WorkflowState(
            symbol: report.items.isEmpty ? "checkmark.circle" : "line.3.horizontal.decrease.circle",
            title: !report.items.isEmpty
              ? "No matches for these filters"
              : model.receipt != nil
                ? "No items left in these results"
                : model.reviewPage == .malware
                  ? "No rule matches in scanned files" : "No matching items found",
            detail: !report.items.isEmpty
              ? "Try a different search or reset your filters."
              : model.reviewPage == .malware
                ? "This does not rule out malware. Skipped files were not assessed."
                : report.skipped > 0 ? "Some items could not be checked." : "This scan is complete."
          )
          .fixedSize(horizontal: false, vertical: true)
          if !report.items.isEmpty {
            Button("Show all results") { model.resetFilters() }.buttonStyle(.bordered)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if model.page == .space && showMap {
        StorageTreemap(rows: rows) { showMap = false }
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows) { item in
              FileRow(item: item, total: total, group: groupNumbers[item.group ?? ""])
              Divider()
            }
          }
        }.listSurface().id(model.filter)
      }
      if let app = model.relatedApp {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(
              "\(app.name) · \(model.loadingRelated ? "Looking for related data…" : "Matching Library data (optional)")"
            ).fontWeight(.semibold)
            Spacer()
            Text("May include personal data").foregroundStyle(Color.caution)
          }
          if model.related.isEmpty && !model.loadingRelated {
            Text(
              model.relatedError.isEmpty
                ? "No accessible exact bundle ID matches." : model.relatedError
            ).foregroundStyle(model.relatedError.isEmpty ? Color.muted : Color.caution)
          }
          if !model.related.isEmpty {
            ScrollView {
              ForEach(model.related) { item in FileRow(item: item, total: 0, group: nil) }
            }.frame(height: min(125, CGFloat(model.related.count) * 64))
          }
        }
      }
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          if let count = report.reused, count > 0 {
            Label("Quick rescan · \(count) folders reused", systemImage: "bolt")
              .font(.caption).foregroundStyle(Color.sea)
              .help(
                "Recent folder sizes may lag behind changes. Use Full Scan to remeasure every item."
              )
          }
          if let receipt = model.receipt {
            Label(receipt, systemImage: "checkmark.circle.fill").foregroundStyle(Color.sea)
              .font(.system(size: 12, weight: .semibold)).lineLimit(2)
          }
          Text(
            "\(report.visited.formatted()) checked  ·  \(report.skipped.formatted()) skipped  ·  \(Double(report.millis)/1000,specifier:"%.2f") s"
          )
          .font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.muted).help(
            "Original scan. Skips include links, offline or inaccessible paths and other volumes. Sizes are logical estimates."
          )
        }
        Spacer(minLength: 0)
        if model.page == .startup {
          Button("Open Login Items…") {
            NSWorkspace.shared.open(
              URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
          }.buttonStyle(ActionStyle())
        }
        if model.page.review {
          let selected = model.chosen
          if !selected.isEmpty {
            Button("Clear") { model.resetSelection() }.foregroundStyle(Color.sea)
            let relatedIDs = Set(model.related.map(\.id))
            let hidden =
              index.visibleIDs.map { ids in
                selected.lazy.filter { !ids.contains($0.id) && !relatedIDs.contains($0.id) }.count
              } ?? 0
            VStack(alignment: .trailing, spacing: 2) {
              Text("\(selected.count) selected · \(size(selected.total))").fontWeight(.semibold)
                .monospacedDigit()
              if hidden > 0 {
                Text("\(hidden) hidden by filters").font(.caption).foregroundStyle(Color.caution)
              }
            }.fixedSize()
          }
          Button("Review Selection") { model.confirm = true }.buttonStyle(ActionStyle()).disabled(
            selected.isEmpty || model.loadingRelated)
        }
      }
    }
  }
}

// Keep icon lookups out of checkbox updates. Lazy rows release their image with the list.
private struct AppIcon: View {
  let path: String
  @State private var icon: NSImage?
  var body: some View {
    Group {
      if let icon {
        Image(nsImage: icon).resizable()
      } else {
        Image(systemName: "app").foregroundStyle(Color.sea)
      }
    }.frame(width: 32, height: 32).task(id: path) {
      guard icon == nil, !Task.isCancelled else { return }
      icon = NSWorkspace.shared.icon(forFile: path)
    }
  }
}

struct FileRow: View {
  @EnvironmentObject var model: Model
  let item: Item
  let total: Int64
  let group: Int?
  @State private var hover = false
  var chosen: Bool { model.selected.contains(item.id) }
  var project: Bool { model.page == .developer && model.devScope == 0 }
  var title: String {
    if project {
      let parent = item.url.deletingLastPathComponent().lastPathComponent
      return parent.isEmpty ? item.name : parent
    }
    return item.name
  }
  var subtitle: String {
    if !project { return shortPath(item.url.deletingLastPathComponent().path) }
    let prefix = model.folder.path == "/" ? "/" : model.folder.path + "/"
    return item.path.hasPrefix(prefix)
      ? String(item.path.dropFirst(prefix.count)) : shortPath(item.path)
  }
  var hint: String {
    if model.exclusions.blocks(item.path) {
      return "Locked by a cleanup exclusion. Review Exclusions to change it."
    }
    if model.stale.contains(item.id) {
      return "Changed since the scan. Rescan to check this item again."
    }
    if project && !item.complete {
      return
        "Locked for review. Contains protected project data or entries that could not be checked."
    }
    if model.evicting { return "Only downloaded iCloud files are eligible for local removal." }
    return "Unavailable for this action. Check permissions or the containing app."
  }
  var canOpen: Bool {
    model.page == .space && item.directory && item.url.pathExtension.lowercased() != "app"
  }
  func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
  var body: some View {
    let locked = model.locked(item)
    HStack(spacing: 11) {
      if model.page.review {
        Toggle(
          title,
          isOn: Binding(
            get: { chosen }, set: { value in if value != chosen { model.toggle(item) } })
        )
        .labelsHidden().toggleStyle(.checkbox).disabled(locked).accessibilityLabel(
          title + " " + item.kind)
      }
      if item.kind == "Applications" {
        AppIcon(path: item.path)
      } else if project {
        Image(
          systemName: item.kind == "Rust builds"
            ? "shippingbox.fill" : "folder.fill.badge.gearshape"
        )
        .font(.system(size: 17, weight: .medium)).foregroundStyle(Color.sea)
        .frame(width: 34, height: 34).background(
          Color.selected, in: RoundedRectangle(cornerRadius: 9))
      } else {
        Image(systemName: item.directory ? "folder.fill" : "doc.fill").foregroundStyle(
          item.directory ? Color.sea : Color.muted
        ).font(.system(size: 21)).frame(width: 28)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(title).lineLimit(1).truncationMode(.middle).font(
          .system(size: 14, weight: .medium))
        Text(subtitle).lineLimit(1).truncationMode(.middle)
          .font(.system(size: 12)).foregroundStyle(Color.muted)
      }
      Spacer(minLength: 6)
      if locked && model.page.review {
        Image(systemName: "lock.fill").foregroundStyle(Color.caution).help(hint)
          .accessibilityLabel(hint)
      }
      if model.page == .developer {
        Text(
          Date(timeIntervalSince1970: Double(item.modified)),
          format: .dateTime.month(.abbreviated).day().year()
        ).font(.caption).monospacedDigit().fixedSize()
          .foregroundStyle(Color.muted)
      }
      if model.page == .space && total > 0 {
        ProgressView(value: Double(item.bytes) / Double(total)).frame(width: 125)
      } else {
        Text(group.map { "Group \($0)" } ?? item.kind).foregroundStyle(
          project ? Color.sea : Color.muted
        )
        .font(.system(size: 12, weight: .medium)).lineLimit(1)
        .frame(width: project ? 125 : nil, alignment: .leading)
      }
      if model.page != .startup {
        Text(size(item.bytes)).fontWeight(.semibold).monospacedDigit().frame(
          width: 82, alignment: .trailing)
      }
      RevealButton(url: item.url)
      if canOpen {
        Button {
          model.explore(item.url)
        } label: {
          Image(systemName: "chevron.right")
        }.help("Explore folder").accessibilityLabel("Explore " + title)
      }
    }.padding(.horizontal, 14).frame(height: 60)
      .background(chosen ? Color.selected : hover ? Color.paper : .clear)
      .overlay(alignment: .leading) { if chosen { Rectangle().fill(Color.sea).frame(width: 3) } }
      .contentShape(Rectangle()).onHover { hover = $0 }
      .onTapGesture {
        if canOpen {
          model.explore(item.url)
        } else if model.page.review {
          if locked {
            model.notice = Notice(
              title: model.exclusions.blocks(item.path)
                ? "Excluded from cleanup" : "Review in Finder",
              body: hint)
          } else {
            model.toggle(item)
          }
        } else {
          reveal()
        }
      }.help(item.path)
      .contextMenu {
        Button("Reveal in Finder") { reveal() }
        Button("Copy Path") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(item.path, forType: .string)
        }
        if model.page.review {
          Divider()
          if model.exclusions.blocks(item.path) {
            Button("Manage Exclusions…") { model.showExclusions = true }
          } else {
            Button("Exclude from Cleanup") { model.exclude([item.path]) }
          }
        }
      }
  }
}

struct Confirmation: View {
  @EnvironmentObject var model: Model
  var body: some View {
    let targets = model.chosen
    VStack(alignment: .leading, spacing: 16) {
      Text(
        model.evicting
          ? "Remove local downloads?"
          : model.synced
            ? "Move synced files to Trash on all devices?"
            : targets.count == 1 ? "Move 1 item to Trash?" : "Move \(targets.count) items to Trash?"
      )
      .sectionTitle()
      Text(
        model.evicting
          ? "Only fully uploaded, current iCloud files will have their local copy removed. Download them again from Finder."
          : model.synced
            ? "This can delete files from the cloud and other devices, including shared folders. Recovery depends on your provider. Check every path."
            : "Review all paths, including any hidden by filters. Folders include their entire contents. Quit affected apps first."
      )
      if targets.contains(where: { $0.kind == "Rust builds" }) {
        Label(
          "Cargo rebuilds target on the next build. Stop running builds and keep any custom files you saved there.",
          systemImage: "shippingbox"
        )
        .foregroundStyle(Color.sea).fixedSize(horizontal: false, vertical: true)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 9) {
          ForEach(targets) { item in
            HStack(alignment: .top) {
              Text(item.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              Spacer()
              Text(size(item.bytes)).foregroundStyle(Color.muted)
            }
            Divider()
          }
        }
      }.frame(maxHeight: 240)
      Text(
        model.evicting
          ? "Estimated local size · \(size(targets.total))"
          : "Estimated size · \(size(targets.total)). Lightning McClean won’t empty Trash."
      ).foregroundStyle(
        Color.muted)
      HStack {
        Spacer()
        Button("Cancel") { model.confirm = false }.keyboardShortcut(.cancelAction)
        Button(
          model.evicting
            ? "Remove Downloads" : model.synced ? "Move Synced Files to Trash" : "Move to Trash",
          role: .destructive
        ) { model.trash() }.buttonStyle(
          ActionStyle(color: Color.destructive))
      }
    }.padding(24).frame(width: 560).sheetSurface()
  }
}
