import SwiftUI

struct HistoryView: View {
  @AppStorage("historyRoot") var path = home.appendingPathComponent("Downloads").path
  @State private var all = [StorageSnapshot]()
  @State private var start: UUID?
  @State private var end: UUID?
  @State private var tracked = History.tracked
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
  func refresh(capture: Bool = false, erase: Bool = false) {
    busy = true
    error = ""
    let root = path
    Task {
      do {
        all = try await Task.detached(priority: .utility) {
          if erase { return try History.save(nil) }
          if capture { return try History.save(History.capture(root)) }
          return try History.load()
        }.value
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
      path = url.resolvingSymlinksInPath().path
      reset()
    }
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
          Menu("Folders") {
            Button("Choose Folder…") { choose() }
            ForEach(Set(all.map(\.root) + [tracked].compactMap { $0 }).sorted(), id: \.self) {
              root in
              Button(shortPath(root)) {
                path = root
                reset()
              }
            }
            Divider()
            Button("Clear All History…") { clear = true }
          }.frame(width: 108)
        }
        Toggle(
          "Daily snapshot when idle on AC power",
          isOn: Binding(
            get: { tracked == path },
            set: { on in
              do {
                try History.track(on ? path : nil)
                self.error = ""
              } catch { self.error = error.localizedDescription }
              tracked = History.tracked
            })
        ).toggleStyle(.switch).disabled(tracked != nil && tracked != path)
        if tracked == path {
          Text(History.dailyStatus(path)).font(.caption).foregroundStyle(Color.muted)
        }
        if let tracked, tracked != path {
          Button("Tracking \(shortPath(tracked)) · Open to disable") {
            path = tracked
            reset()
          }.foregroundStyle(Color.sea)
        }
      }.padding(14).background(Color(0xf3f7f9), in: RoundedRectangle(cornerRadius: 12))
      if !error.isEmpty { Text(error).foregroundStyle(.orange) }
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
            .orange)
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
                let color = row.change > 0 ? Color(0xb35018) : Color.sea
                Capsule().fill(color.opacity(0.65)).frame(
                  width: max(
                    2,
                    125 * CGFloat(abs(row.change)) / CGFloat(max(1, abs(rows.first?.change ?? 0)))),
                  height: 6)
                Text(signed(row.change)).monospacedDigit().foregroundStyle(color).frame(
                  width: 100, alignment: .trailing)
                Button {
                  NSWorkspace.shared.activateFileViewerSelecting([
                    URL(fileURLWithPath: path).appendingPathComponent(row.name)
                  ])
                } label: {
                  Image(systemName: "magnifyingglass")
                }.help("Reveal in Finder").disabled(row.aggregate || row.after == nil)
              }.padding(14)
              Divider()
            }
          }
        }.panel()
        Text(
          "Logical sizes · up to 512 entries per snapshot · \(after.summary.visited.formatted()) checked · \(after.summary.skipped) skipped"
        ).foregroundStyle(Color.muted).font(.caption)
      } else {
        VStack(spacing: 12) {
          Image(systemName: "clock.arrow.circlepath").font(.system(size: 42)).foregroundStyle(
            Color.sea)
          Text(
            after.map { "Baseline saved · " + size($0.summary.total) }
              ?? "Capture your first baseline"
          ).sectionTitle()
          Text(
            after == nil
              ? "Choose a folder and take a snapshot to begin."
              : "Take another snapshot later to see what changed."
          ).foregroundStyle(Color.muted)
          if let after {
            Text(after.date.formatted() + " · \(after.summary.skipped) skipped").foregroundStyle(
              Color.muted)
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }.disabled(busy).onAppear { refresh() }
      .alert("Clear history for every folder?", isPresented: $clear) {
        Button("Cancel", role: .cancel) {}
        Button("Clear History", role: .destructive) { refresh(erase: true) }
      } message: {
        Text("This removes local size records. Scheduled snapshots will continue.")
      }
  }
}
