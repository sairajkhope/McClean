import SwiftUI

struct HistoryView: View {
  @Environment(\.scenePhase) private var phase
  @State private var rules = [GrowthRule]()
  @State private var editRule = false
  private var rule: GrowthRule? { rules.first { $0.root == path } }
  @AppStorage("historyRoot") var path = home.appendingPathComponent("Downloads").path
  @State private var all = [StorageSnapshot]()
  @State private var start: UUID?
  @State private var end: UUID?
  @State private var tracked: String?
  @State private var daily = ""
  @State private var busy = false
  @State private var clear = false
  @State private var error = ""
  var snapshots: [StorageSnapshot] { all.filter { $0.root == path } }
  var before: StorageSnapshot? { snapshots.first { $0.id == start } }
  var after: StorageSnapshot? { snapshots.first { $0.id == end } }
  func reset() {
    start = snapshots.dropLast().last?.id
    end = snapshots.last?.id
  }
  func updateTracking() {
    tracked = History.tracked
    daily = tracked.map(History.dailyStatus) ?? ""
  }
  func schedule(_ on: Bool) {
    busy = true
    error = ""
    let target = on ? path : nil
    MenuSession.shared.operations += 1
    Task {
      defer { MenuSession.shared.operations -= 1 }
      do {
        try await Task.detached(priority: .utility) { try History.track(target) }.value
      } catch { self.error = error.localizedDescription }
      updateTracking()
      busy = false
    }
  }
  func apply(_ change: GrowthRules.Change) { refresh(change: change) }

  func refresh(capture: Bool = false, erase: Bool = false, change: GrowthRules.Change? = nil) {
    guard !busy else { return }
    busy = true
    error = ""
    updateTracking()
    let root = path
    MenuSession.shared.operations += 1
    Task {
      defer { MenuSession.shared.operations -= 1 }
      do {
        let result = try await Task.detached(priority: .utility) {
          if let change { try GrowthRules().apply(change) }
          let records: [StorageSnapshot]
          if erase {
            records = try History.save(nil)
          } else if capture {
            records = try History.save(History.capture(root))
          } else {
            records = try History.load()
          }
          do { return (records, try GrowthRules().load(), "") } catch {
            return (records, [], error.localizedDescription)
          }
        }.value
        all = result.0
        rules = result.1
        error = result.2
        if change == nil || before == nil || after == nil { reset() }
      } catch let failure as History.AlertSaveFailure {
        all = failure.snapshots
        rules = []
        error = failure.localizedDescription
        reset()
      } catch { self.error = error.localizedDescription }
      busy = false
    }
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.directoryURL = URL(fileURLWithPath: path)
    if panel.runModal() == .OK, let url = panel.url {
      guard let physical = Background.physicalPath(url) else {
        error = "Choose an accessible folder."
        return
      }
      path = physical
      reset()
    }
  }
  func folderName(_ root: String) -> String {
    if let rule = rules.first(where: { $0.root == root }) {
      return shortPath(root)
        + (rule.event?.dismissed == false
          ? " · Growth alert" : rule.enabled ? " · Rule on" : " · Rule paused")
    }
    return shortPath(root)
  }
  func signed(_ n: Int64) -> String { (n > 0 ? "+" : "") + size(n) }
  func dates(_ title: String, _ selection: Binding<UUID?>, _ choices: [StorageSnapshot])
    -> some View
  {
    Picker(title, selection: selection) {
      ForEach(choices) { snap in
        Text(snap.date.formatted(date: .abbreviated, time: .standard)).tag(Optional(snap.id))
      }
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Storage Time Machine").heading()
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button {
          editRule = true
        } label: {
          Label("Growth Rules", systemImage: "chart.line.uptrend.xyaxis")
        }
        .buttonStyle(.bordered)
        Button("Take Snapshot") { refresh(capture: true) }.buttonStyle(ActionStyle())
      }
      Text(
        "Compare folder sizes over time. The last 30 snapshots store names and sizes locally. File contents aren’t saved."
      ).foregroundStyle(Color.muted)
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Image(systemName: "folder.fill").foregroundStyle(Color.sea)
          Text(shortPath(path)).lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("Choose Folder…") { choose() }.buttonStyle(.bordered)
          Menu("Folders") {
            ForEach(
              Set(all.map(\.root) + rules.map(\.root) + [tracked].compactMap { $0 }).sorted(),
              id: \.self
            ) {
              root in
              Button(folderName(root)) {
                path = root
                reset()
              }
            }
            Divider()
            Button("Clear All History…") { clear = true }
          }.frame(width: 108)
        }
        HStack {
          Toggle(
            "Daily snapshot when idle on AC power",
            isOn: Binding(
              get: { tracked == path },
              set: schedule)
          ).toggleStyle(.switch).disabled(tracked != nil && tracked != path)
          Spacer()
          Button {
            refresh()
          } label: {
            Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
          }.buttonStyle(TileStyle()).help("Refresh saved snapshots (⌘R)")
            .accessibilityLabel("Refresh saved snapshots").keyboardShortcut("r")
        }
        if tracked == path {
          Text(daily).font(.caption).foregroundStyle(Color.muted)
        }
        if let tracked, tracked != path {
          Button("Tracking \(shortPath(tracked)) · Open to disable") {
            path = tracked
            reset()
          }.foregroundStyle(Color.sea)
        }
      }.padding(14).background(Color.wash, in: RoundedRectangle(cornerRadius: 12))
      if let rule { GrowthStatus(rule: rule, snapshots: snapshots, apply: apply) }
      if !error.isEmpty { Text(error).foregroundStyle(Color.caution) }
      if let before, let after {
        HStack {
          dates("From", $start, snapshots.filter { $0.date <= after.date && $0.id != after.id })
          dates("To", $end, snapshots.filter { $0.date >= before.date && $0.id != before.id })
        }
        let rows = after.changes(from: before)
        HStack {
          Text("\(signed(after.summary.total-before.summary.total)) in folder").sectionTitle()
          Spacer()
          if let old = before.free, let now = after.free {
            Text("\(signed(now-old)) free on volume").foregroundStyle(Color.muted)
          }
        }
        if before.summary.skipped + after.summary.skipped > 0 {
          Text("Partial comparison · unavailable paths may look like changes.").foregroundStyle(
            Color.caution)
        }
        ScrollView {
          LazyVStack(spacing: 0) {
            if rows.isEmpty { Text("No size changes").padding(32) }
            ForEach(rows) { row in
              HStack {
                VStack(alignment: .leading, spacing: 4) {
                  Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                  Text((row.before.map(size) ?? "New") + " → " + (row.after.map(size) ?? "Removed"))
                    .foregroundStyle(Color.muted).font(.caption)
                }
                Spacer()
                let color = row.change > 0 ? Color.caution : Color.sea
                Capsule().fill(color.opacity(0.65)).frame(
                  width: max(
                    2,
                    125 * CGFloat(abs(row.change)) / CGFloat(max(1, abs(rows.first?.change ?? 0)))),
                  height: 6)
                Text(signed(row.change)).monospacedDigit().foregroundStyle(color).frame(
                  width: 100, alignment: .trailing)
                RevealButton(url: URL(fileURLWithPath: path).appendingPathComponent(row.name))
                  .disabled(row.aggregate || row.after == nil)
              }.padding(14)
              Divider()
            }
          }
        }.listSurface()
        Text(
          "Logical sizes · up to 512 entries per snapshot · \(after.summary.visited.formatted()) checked · \(after.summary.skipped) skipped"
        ).foregroundStyle(Color.muted).font(.caption)
      } else {
        WorkflowState(
          symbol: "clock.arrow.circlepath",
          title: busy
            ? "Reading folder sizes…"
            : after.map { "Baseline saved · " + size($0.summary.total) }
              ?? "Capture your first baseline",
          detail: busy
            ? ""
            : after.map {
              $0.date.formatted()
                + " · \($0.summary.skipped) skipped\nTake another snapshot later to see what changed."
            }
              ?? "Choose a folder and take a snapshot to begin.", loading: busy)
      }
    }.disabled(busy).onAppear { refresh() }
      .onChange(of: phase) {
        if phase == .active && !editRule && !clear && tracked != nil { refresh() }
      }
      .onReceive(DistributedNotificationCenter.default().publisher(for: History.captured)) { _ in
        if phase == .active && !editRule && !clear && tracked != nil { refresh() }
      }
      .sheet(isPresented: $editRule) {
        GrowthEditor(draft: rule ?? GrowthRule(root: path), existing: rule != nil, apply: apply)
      }
      .alert("Clear history for every folder?", isPresented: $clear) {
        Button("Cancel", role: .cancel) {}
        Button("Clear History", role: .destructive) { refresh(erase: true) }
      } message: {
        Text(
          "This removes size records and growth plans. Rules and scheduled snapshots will continue."
        )
      }
  }
}
