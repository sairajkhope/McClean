import SwiftUI

extension Array where Element == Item {
  var total: Int64 { reduce(0) { $0 + $1.bytes } }
}
struct Results: View {
  @EnvironmentObject var model: Model
  var page: Page { model.page }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        if page == .smart {
          Button {
            model.go(.home)
          } label: {
            Image(systemName: "arrow.left").font(.title2)
          }.help("Back to Overview")
        }
        Text(page.rawValue).heading()
        Spacer()
        if model.scanning {
          Button("Cancel") { model.clear() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
        } else if page != .developer || model.devScope != 2 {
          Button {
            model.scan()
          } label: {
            Label(
              model.report == nil ? "Scan" : "Rescan",
              systemImage: model.report == nil ? "viewfinder" : "arrow.clockwise")
          }.buttonStyle(ActionStyle())
        }
      }
      Text(page.description).font(.system(size: 14)).foregroundStyle(Color.muted)
      if page == .malware { ProtectionOptions() }
      if page == .cloud { CloudOptions() }
      if page == .developer {
        HStack {
          Picker("Scope", selection: $model.devScope) {
            Text("Projects").tag(0)
            Text("AI models").tag(1)
            Text("Docker").tag(2)
          }.labelsHidden().pickerStyle(.segmented).frame(width: 325)
            .onChange(of: model.devScope) { _, _ in model.clear() }
          Spacer()
          if model.devScope != 2 {
            Picker("Modified", selection: $model.devAge) {
              Text("Any time").tag(0)
              ForEach([30, 90, 180], id: \.self) { Text("Over \($0) days ago").tag($0) }
            }.frame(width: 230).onChange(of: model.devAge) { _, _ in model.resetSelection() }
          }
        }
        if model.devScope == 1 {
          Text("Hugging Face and LM Studio · removing models may require another download.")
            .foregroundStyle(Color.muted)
        }
      }
      if page.folder && (page != .developer || model.devScope == 0) {
        HStack {
          if page == .space && model.folder.path != "/" {
            Button {
              model.folder.deleteLastPathComponent()
              model.scan()
            } label: {
              Image(systemName: "arrow.up")
            }.help("Scan parent folder")
          }
          Image(systemName: "folder.fill").foregroundStyle(Color.sea)
          Text(shortPath(model.folder.path)).lineLimit(1).truncationMode(.middle)
          Spacer()
          if page == .large {
            Picker("At least", selection: $model.threshold) {
              ForEach([10, 50, 100, 500, 1000, 5000], id: \.self) { n in
                Text(size(Int64(n) * 1_000_000)).tag(n)
              }
            }.frame(width: 155).onChange(of: model.threshold) { _, _ in model.clear() }
          }
          Button("Choose Folder…") { model.chooseFolder() }.buttonStyle(.bordered)
        }.padding(12).background(Color(0xf3f7f9), in: RoundedRectangle(cornerRadius: 10)).disabled(
          model.scanning)
      }
      if page == .developer && model.devScope == 2 {
        DockerView()
      } else if model.scanning {
        VStack(spacing: 16) {
          ProgressView().controlSize(.large)
          Text("Scanning…").sectionTitle()
          Text(
            model.visited == 0
              ? "Checking files on this Mac" : "\(model.visited.formatted())+ entries checked"
          ).foregroundStyle(Color.muted)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let report = model.report {
        Review(report: report)
      } else {
        VStack(spacing: 14) {
          Image(systemName: page.symbol).font(.system(size: 42)).foregroundStyle(Color.sea)
          Text(
            page == .developer && model.devScope == 1
              ? "Ready to scan model caches"
              : page.folder ? "Ready to scan \(model.folder.lastPathComponent)" : "Ready to scan"
          )
          .sectionTitle().lineLimit(1)
          Text(
            page == .duplicates
              ? "Files are compared locally using SHA-256." : "Scanning won’t change any files."
          ).foregroundStyle(Color.muted)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }
}

struct Review: View {
  @EnvironmentObject var model: Model
  let report: Report
  var body: some View {
    let rows = model.filtered
    let categories = Set(report.items.map(\.kind)).sorted()
    let total = rows.total
    let groupNumbers = Dictionary(
      uniqueKeysWithValues: Set(rows.compactMap(\.group)).sorted().enumerated().map { ($1, $0 + 1) }
    )
    VStack(spacing: 12) {
      HStack(spacing: 10) {
        Text(rows.count == 1 ? "1 item" : "\(rows.count.formatted()) items").fontWeight(.semibold)
        if model.page != .startup { Text(size(total)).foregroundStyle(Color.muted) }
        Spacer()
        if !groupNumbers.isEmpty {
          Text("\(groupNumbers.count) groups").foregroundStyle(Color.muted)
          Button("Select extra copies") { model.selectCopies() }.buttonStyle(.bordered)
        }
        if [.smart, .cleanup].contains(model.page) && model.filter != "All" && !rows.isEmpty {
          Button("Select filtered") {
            model.selected.formUnion(rows.filter { !$0.locked }.map(\.id))
          }.buttonStyle(.bordered)
        }
        if categories.count > 1 {
          Picker("Category", selection: $model.filter) {
            ForEach(["All"] + categories, id: \.self) { Text($0) }
          }.labelsHidden().frame(width: 155)
        }
        HStack {
          Image(systemName: "magnifyingglass")
          TextField("Search paths", text: $model.query).textFieldStyle(.plain)
          if !model.query.isEmpty {
            Button {
              model.query = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }
          }
        }.padding(8).frame(width: 175).background(
          Color(0xf2f5f7), in: RoundedRectangle(cornerRadius: 8))
      }
      if rows.isEmpty {
        Text(
          report.items.isEmpty && model.page == .malware
            ? "No rule matches in the files scanned. This does not rule out malware."
            : report.items.isEmpty
              ? "No matching items found in the scanned locations."
              : "No matches for these filters."
        ).foregroundStyle(Color.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows) { item in
              FileRow(item: item, total: total, group: groupNumbers[item.group ?? ""])
              Divider()
            }
          }
        }.panel().id(model.filter)
      }
      if let app = model.relatedApp {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(
              "\(app.name) · \(model.loadingRelated ? "Looking for related data…" : "Matching Library data (optional)")"
            ).fontWeight(.semibold)
            Spacer()
            Text("May include personal data").foregroundStyle(.orange)
          }
          if model.related.isEmpty && !model.loadingRelated {
            Text("No accessible exact bundle ID matches.").foregroundStyle(Color.muted)
          }
          if !model.related.isEmpty {
            ScrollView {
              ForEach(model.related) { item in FileRow(item: item, total: 0, group: nil) }
            }.frame(height: min(125, CGFloat(model.related.count) * 64))
          }
        }
      }
      HStack {
        Text(
          "\(report.visited.formatted()) checked  ·  \(report.skipped.formatted()) skipped  ·  \(Double(report.millis)/1000,specifier:"%.2f") s"
        )
        .font(.system(size: 12)).foregroundStyle(Color.muted).help(
          "Skipped entries include links, offline or inaccessible paths and other volumes. Sizes are logical estimates."
        )
        Spacer()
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
            Text("\(selected.count) selected · \(size(selected.total))").fontWeight(.medium)
          }
          Button("Review Selection") { model.confirm = true }.buttonStyle(ActionStyle()).disabled(
            selected.isEmpty || model.loadingRelated)
        }
      }
    }
  }
}

struct FileRow: View {
  @EnvironmentObject var model: Model
  let item: Item
  let total: Int64
  let group: Int?
  var chosen: Bool { model.selected.contains(item.id) }
  var canOpen: Bool {
    model.page == .space && item.directory && item.url.pathExtension.lowercased() != "app"
  }
  func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
  var body: some View {
    HStack(spacing: 12) {
      if model.page.review {
        Toggle(item.name, isOn: Binding(get: { chosen }, set: { _ in model.toggle(item) }))
          .labelsHidden().toggleStyle(.checkbox).disabled(model.locked(item))
      }
      if item.kind == "Applications" {
        Image(nsImage: NSWorkspace.shared.icon(forFile: item.path)).resizable().frame(
          width: 32, height: 32)
      } else {
        Image(systemName: item.directory ? "folder.fill" : "doc.fill").foregroundStyle(
          item.directory ? Color(0x58aee4) : Color(0x8b9daa)
        ).font(.system(size: 21)).frame(width: 28)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(item.name).lineLimit(1).truncationMode(.middle).font(
          .system(size: 14, weight: .medium))
        Text(shortPath(item.url.deletingLastPathComponent().path)).lineLimit(1).truncationMode(
          .middle
        ).font(.system(size: 12)).foregroundStyle(Color.muted)
      }
      Spacer(minLength: 6)
      if model.locked(item) {
        Image(systemName: "lock.fill").help(
          "Unavailable for this action. Check sync status, permissions or the containing app.")
      }
      if model.page == .developer {
        Text(Date(timeIntervalSince1970: Double(item.modified)), style: .date).font(.caption)
          .foregroundStyle(Color.muted)
      }
      if model.page == .space && total > 0 {
        ProgressView(value: Double(item.bytes) / Double(total)).frame(width: 125)
      } else {
        Text(group.map { "Group \($0)" } ?? item.kind).foregroundStyle(Color.muted).font(
          .system(size: 12))
      }
      if model.page != .startup {
        Text(size(item.bytes)).monospacedDigit().frame(width: 94, alignment: .trailing)
      }
      Button {
        reveal()
      } label: {
        Image(systemName: "magnifyingglass").frame(width: 22, height: 24)
      }.help("Reveal in Finder").foregroundStyle(Color.muted)
      if canOpen {
        Button {
          model.folder = item.url
          model.scan()
        } label: {
          Image(systemName: "chevron.right")
        }.help("Explore folder")
      }
    }.padding(.horizontal, 14).frame(height: 60)
      .background(chosen ? Color(0xe9f8f5) : .clear).contentShape(Rectangle())
      .onTapGesture {
        if canOpen {
          model.folder = item.url
          model.scan()
        } else if model.page.review {
          model.toggle(item)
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
      .font(.title2.bold())
      Text(
        model.evicting
          ? "Only fully uploaded, current iCloud files will have their local copy removed. Download them again from Finder."
          : model.synced
            ? "This can delete files from the cloud and other devices, including shared folders. Recovery depends on your provider. Check every path."
            : "Review all paths, including any hidden by filters. Folders include their entire contents. Quit affected apps first."
      )
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 9) {
          ForEach(targets) { item in
            HStack(alignment: .top) {
              Text(item.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
              Spacer()
              Text(size(item.bytes)).foregroundStyle(.secondary)
            }
            Divider()
          }
        }
      }.frame(maxHeight: 240)
      Text("Estimated size · \(size(targets.total)). McClean won’t empty Trash.").foregroundStyle(
        .secondary)
      HStack {
        Spacer()
        Button("Cancel") { model.confirm = false }.keyboardShortcut(.cancelAction)
        Button(
          model.evicting
            ? "Remove Downloads" : model.synced ? "Move Synced Files to Trash" : "Move to Trash",
          role: .destructive
        ) { model.trash() }.buttonStyle(
          ActionStyle(color: Color(0xb43838)))
      }
    }.padding(24).frame(width: 560).preferredColorScheme(.light)
  }
}
