import SwiftUI

extension GrowthRule {
  fileprivate var headline: String {
    guard let event else { return "Growth alerts" }
    return (individual ? "An item grew by " : "Folder grew by ") + size(event.change)
  }
}

// One small, bounded settings read when Overview appears or becomes active.
// No history decoding, file scanning, timers or notification permission prompt.
struct GrowthBanner: View {
  @EnvironmentObject private var model: Model
  @Environment(\.scenePhase) private var phase
  @AppStorage("historyRoot") private var root = home.appendingPathComponent("Downloads").path
  @State private var pending = [GrowthRule]()
  @State private var changed = false

  var body: some View {
    VStack(spacing: 0) {
      if let latest = pending.first {
        Button {
          root = latest.root
          model.go(.history)
        } label: {
          HStack(spacing: 10) {
            Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Color.sea)
            VStack(alignment: .leading, spacing: 2) {
              Text(latest.headline).fontWeight(.semibold)
              Text(shortPath(latest.root)).foregroundStyle(Color.muted)
                .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Text(pending.count > 1 ? "\(pending.count) alerts" : "Review growth")
              .foregroundStyle(Color.sea)
            Image(systemName: "chevron.right").foregroundStyle(Color.muted)
          }.padding(12).contentShape(Rectangle())
        }.buttonStyle(TileStyle()).panel().padding(.top, 12)
      }
    }
    .onReceive(DistributedNotificationCenter.default().publisher(for: History.captured)) { _ in
      changed.toggle()
    }
    .task(id: [phase == .active, changed]) {
      guard phase == .active else { return }
      let rules = await Task.detached(priority: .utility) {
        (try? GrowthRules().load()) ?? []
      }.value
      guard !Task.isCancelled else { return }
      pending = rules.filter { $0.enabled && $0.event?.dismissed == false }
        .sorted { ($0.event?.date ?? .distantPast) > ($1.event?.date ?? .distantPast) }
    }
  }
}

struct GrowthEditor: View {
  @State var draft: GrowthRule
  let existing: Bool
  let apply: (GrowthRules.Change) -> Void
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("Growth rules").sectionTitle()
      Label(shortPath(draft.root), systemImage: "folder.fill")
        .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.sea).help(draft.root)
      Toggle("Create a review plan after snapshots", isOn: $draft.enabled)
        .toggleStyle(.switch)
      VStack(alignment: .leading, spacing: 14) {
        Picker("When", selection: $draft.individual) {
          Text("The folder grows by at least").tag(false)
          Text("A top-level item grows by at least").tag(true)
        }
        Picker("Growth", selection: $draft.thresholdMB) {
          ForEach(GrowthRule.limits, id: \.self) { value in
            Text(size(value * 1_000_000)).tag(value)
          }
        }
        if draft.individual {
          TextField("Name contains (optional)", text: $draft.contains).textFieldStyle(
            .roundedBorder)
          if draft.contains.utf8.count > 256 {
            Text("Use a shorter name filter.").font(.caption).foregroundStyle(Color.caution)
          }
        }
        Picker("Review folders in", selection: $draft.review) {
          ForEach(GrowthRule.Review.allCases, id: \.self) { action in
            Text(action.rawValue).tag(action)
          }
        }
      }.disabled(!draft.enabled).padding(16).panel()
      Text(
        "Compares the latest two snapshots, including daily captures. Skipped entries pause comparisons. Alerts appear in Overview and Storage Time Machine. You review every cleanup."
      )
      .font(.system(size: 12)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
      .foregroundStyle(Color.muted)
      HStack {
        if existing {
          Button("Remove Rule") {
            dismiss()
            apply(.remove(draft.root))
          }.foregroundStyle(Color.destructive)
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save Rule") {
          draft.contains =
            draft.individual ? draft.contains.trimmingCharacters(in: .whitespacesAndNewlines) : ""
          dismiss()
          apply(.save(draft))
        }.buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
          .disabled((!existing && !draft.enabled) || !draft.valid)
      }
    }.padding(24).frame(width: 485).sheetSurface()
  }
}

struct GrowthStatus: View {
  let rule: GrowthRule
  let snapshots: [StorageSnapshot]
  let apply: (GrowthRules.Change) -> Void
  @State private var review = false

  var body: some View {
    if let event = rule.event {
      HStack(spacing: 12) {
        Image(systemName: "chart.line.uptrend.xyaxis").foregroundStyle(Color.sea)
        VStack(alignment: .leading, spacing: 2) {
          Text(rule.headline).fontWeight(.semibold)
          Text("Latest snapshot · " + event.date.formatted(date: .abbreviated, time: .shortened))
            .font(.caption).foregroundStyle(Color.muted)
        }
        Spacer()
        Button(event.dismissed ? "Undo Dismissal" : "Dismiss") {
          apply(.dismiss(rule.root, event.after, !event.dismissed))
        }.foregroundStyle(Color.sea)
        Button("Review Plan") { review = true }.buttonStyle(.bordered)
      }.padding(12).background(Color.selected, in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $review) {
          if let before = snapshots.first(where: { $0.id == event.before }),
            let after = snapshots.first(where: { $0.id == event.after })
          {
            GrowthReview(rule: rule, rows: rule.candidates(from: before, to: after))
          } else {
            VStack {
              Text("Newer history is available. Refresh to review it.")
              Button("Close") { review = false }.keyboardShortcut(.cancelAction)
            }.padding(24).sheetSurface()
          }
        }
    } else {
      let partial = snapshots.suffix(2).contains { $0.summary.skipped > 0 }
      Text(
        !rule.enabled
          ? "Growth rule paused."
          : partial
            ? "Growth alerts paused until two consecutive snapshots have no skipped entries."
            : "Growth alert at \(size(rule.threshold)) · \(rule.individual ? "Per item" : "Folder total") · \(rule.review.rawValue)"
      )
      .font(.caption).foregroundStyle(Color.muted)
    }
  }
}

extension GrowthRule {
  var tool: Page {
    switch review {
    case .space: return .space
    case .developer: return .developer
    case .large: return .large
    case .duplicates: return .duplicates
    }
  }

  func destination(_ name: String) -> URL? {
    guard valid, Self.safeName(name) else { return nil }
    return URL(fileURLWithPath: root, isDirectory: true).appendingPathComponent(
      name, isDirectory: false)
  }

  // Never derive an expanded scan scope from a stale name, renamed folder or link.
  func currentDirectory(_ url: URL) -> Bool {
    var file = stat()
    return url.deletingLastPathComponent().path == root && lstat(url.path, &file) == 0
      && file.st_mode & S_IFMT == S_IFDIR && Background.physicalPath(url) == url.path
  }
}

private struct GrowthReview: View {
  @EnvironmentObject private var model: Model
  @Environment(\.dismiss) private var dismiss
  let rule: GrowthRule
  let rows: [StorageSnapshot.Delta]
  @State private var message = ""
  @State private var directories = Set<String>()
  @State private var selection: URL?

  private func scan(_ url: URL) async {
    let entry = rule
    let allowed = await Task.detached(priority: .utility) { entry.currentDirectory(url) }.value
    guard !Task.isCancelled, model.page == .history else { return }
    guard allowed, !model.working, !model.confirm, !model.exclusions.blocks(url.path) else {
      message = "Choose an existing, accessible folder without exclusions."
      selection = nil
      return
    }
    dismiss()
    model.go(rule.tool)
    model.folder = URL(fileURLWithPath: url.path, isDirectory: true)
    model.scan()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Review growth").sectionTitle()
      Text(shortPath(rule.root)).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.sea)
      Text(
        "Largest increases in the latest comparison. Review individual files in Finder or scan a folder with \(rule.review.rawValue). Logical sizes may differ from reclaimable space."
      )
      .font(.system(size: 12)).foregroundStyle(Color.muted).fixedSize(
        horizontal: false, vertical: true)
      if rows.isEmpty {
        WorkflowState(
          symbol: "chart.bar", title: "Growth in grouped entries",
          detail:
            "Only the largest 512 names are saved. Open Space Explorer to inspect this folder.")
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows.prefix(24)) { row in
              if let url = rule.destination(row.name) {
                HStack {
                  Text(row.name).lineLimit(1).truncationMode(.middle).help(row.name)
                  Spacer()
                  Text("+" + size(row.change)).monospacedDigit().foregroundStyle(Color.caution)
                  if model.exclusions.blocks(url.path) {
                    Label("Excluded", systemImage: "lock").font(.caption).foregroundStyle(
                      Color.muted)
                  } else if directories.contains(row.name) {
                    Button("Scan") { selection = url }.buttonStyle(.bordered)
                      .disabled(selection != nil)
                  }
                  RevealButton(url: url)
                }.frame(minHeight: 36).padding(.horizontal, 12).padding(.vertical, 6)
                Divider()
              }
            }
          }
        }.listSurface()
      }
      if !message.isEmpty { Text(message).foregroundStyle(Color.caution) }
      HStack {
        if rows.count > 24 {
          Text("Showing 24 of \(rows.count)").font(.caption).foregroundStyle(Color.muted)
        }
        Spacer()
        Button("Done") { dismiss() }.buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 565, height: 440).sheetSurface().onExitCommand { dismiss() }
      .task {
        let names = rows.prefix(24).map(\.name)
        let entry = rule
        let found = await Task.detached(priority: .utility) {
          Set(
            names.filter { name in
              guard let url = entry.destination(name) else { return false }
              return entry.currentDirectory(url)
            })
        }.value
        if !Task.isCancelled { directories = found }
      }
      .task(id: selection) {
        if let selection { await scan(selection) }
      }
  }
}
