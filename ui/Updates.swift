import SwiftUI

@MainActor final class UpdateModel: ObservableObject {
  @Published var apps = [Change]() {
    didSet {
      counts = apps.reduce(into: [:]) { $0[$1.source, default: 0] += 1 }
      refilter()
    }
  }
  private(set) var counts = [Source: Int]()
  @Published var selected = Set<String>()
  @Published var busy = false
  @Published var scheduled = DailyJob.enabled
  @Published var message = "Check Homebrew, global npm tools and signed Sparkle feeds."
  @Published var confirmInstall = false
  @Published var showSchedule = false
  @Published var report = ""
  @Published var policy = UpdatePolicy.load()
  @Published var filter: Source? { didSet { refilter() } }
  @Published var query = "" { didSet { refilter() } }
  @Published private(set) var checked = false
  @Published private(set) var checking = false
  private var checkTask: Task<([Change], String), Never>?
  private(set) var visible = [Change]()
  private func refilter() {
    visible =
      filter == nil && query.isEmpty
      ? apps
      : apps.filter { change in
        (filter == nil || change.source == filter)
          && (query.isEmpty || change.name.localizedCaseInsensitiveContains(query))
      }
  }
  var chosen: [Change] { apps.filter { selected.contains($0.id) } }

  func cancelCheck() {
    guard checking else { return }
    checkTask?.cancel()
    checking = false
    message = "Stopping after the current check…"
  }
  func check(
    install: Bool = false,
    load: @escaping @Sendable () -> ([Change], String) = { Maintenance.check() }
  ) {
    guard !busy else { return }
    let targets = install ? chosen : []
    guard !install || !targets.isEmpty else { return }
    busy = true
    checking = !install
    message =
      install
      ? "Updating selected apps. Keep Lightning McClean open."
      : "Checking packages and signed feeds…"
    Task {
      defer {
        busy = false
        checking = false
        checkTask = nil
      }
      if install {
        report = await Task.detached(priority: .utility) {
          Maintenance.install(targets)
        }.value
        selected = []
        message = "Refreshing available updates…"
      }
      // A Smart Scan can be canceled before this task's first turn on the main actor.
      guard install || checking else {
        message = checked ? "Check canceled. Previous results shown." : "Check canceled."
        return
      }
      let task = Task.detached(priority: .utility) { load() }
      checkTask = task
      let (fresh, note) = await task.value
      guard !task.isCancelled else {
        message = checked ? "Check canceled. Previous results shown." : "Check canceled."
        return
      }
      // Preserve choices only if both installed and offered versions still match.
      let prior = Set(chosen.map { [$0.id, $0.current, $0.latest] })
      selected = Set(fresh.filter { prior.contains([$0.id, $0.current, $0.latest]) }.map(\.id))
      apps = fresh
      checked = true
      message = "\(fresh.count) available · " + note
    }
  }
  func invalidate() {
    apps = []
    selected = []
    checked = false
    filter = nil
    query = ""
  }
  func action(_ title: String) {
    guard !busy else { return }
    let previous = message
    busy = true
    message = title + "…"
    Task {
      report = await Task.detached {
        if title == "Daily report" {
          guard (try? Background.secure(DailyJob.record)) != nil,
            let file = try? FileHandle(forReadingFrom: DailyJob.record)
          else {
            return "No scheduled check has run yet."
          }
          defer { try? file.close() }
          guard let data = try? file.read(upToCount: 1024 * 1024) else {
            return "Couldn’t read the daily report."
          }
          return String(decoding: data, as: UTF8.self)
        }
        do {
          return try Maintenance.exclusive { try Maintenance.brewTask(title) }
        } catch { return error.localizedDescription }
      }.value
      message = title == "Daily report" ? previous : "Check again to refresh the list."
      busy = false
    }
  }
  @Published var saving = false
  @Published var scheduleError = ""
  func schedule(_ next: UpdatePolicy, enabled: Bool) {
    guard !saving else { return }
    saving = true
    scheduleError = ""
    Task {
      defer { saving = false }
      do {
        try await Task.detached(priority: .utility) {
          if DailyJob.enabled && (!enabled || DailyJob.needsMigration) {
            try DailyJob.configure(enable: false)
          }
          try next.save()
          if enabled && !DailyJob.enabled { try DailyJob.configure(enable: true) }
        }.value
        message = enabled ? "Daily schedule saved." : "Daily schedule is off."
        showSchedule = false
      } catch { scheduleError = error.localizedDescription }
      scheduled = DailyJob.enabled
      policy = UpdatePolicy.load()
    }
  }
  func exclude(_ change: Change) {
    var next = policy
    if next.excluded.contains(change.id) {
      next.excluded.remove(change.id)
    } else {
      next.excluded.insert(change.id)
    }
    do {
      try next.save()
      policy = next
    } catch { message = error.localizedDescription }
  }
}

extension Source {
  fileprivate var automaticTitle: String {
    switch self {
    case .cask: return "Eligible Homebrew apps"
    case .formula: return "Homebrew core formulae and dependencies"
    case .npm: return "Global npm tools · public registry patch updates only"
    case .sparkle: return "Closed, signed Sparkle apps"
    }
  }
}

struct ScheduleSheet: View {
  @EnvironmentObject var state: UpdateModel
  @State var draft: UpdatePolicy
  @State var enabled: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("Daily maintenance").sectionTitle()
      Toggle("Check once daily from noon while signed in", isOn: $enabled).toggleStyle(.switch)
      Text(
        "The scheduled helper runs with Lightning McClean closed, checks vendor feeds and package registries, saves a local report and exits. Keep the app in its current location."
      ).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Toggle(
            "Wait for five idle minutes, AC power and no detected builds",
            isOn: Binding(get: { draft.quiet }, set: { draft.quietOnly = $0 }))
          Text("If deferred, retry hourly until midnight. Low Power Mode counts as busy.").font(
            .caption
          )
          .foregroundStyle(Color.muted)
          Toggle("Refresh Homebrew itself with brew update", isOn: $draft.refreshBrew)
          Text("Install automatically").fontWeight(.semibold)
          ForEach(Source.allCases, id: \.self) { src in
            Toggle(
              src.automaticTitle,
              isOn: Binding(
                get: { draft.activeSources.contains(src) },
                set: { draft.setAutomatic(src, enabled: $0) }))
          }
          Text(
            "For reports only, turn off upgrades and Homebrew refresh. Packages can affect dependencies and running tools. npm lifecycle scripts are disabled."
          ).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
          if !draft.excluded.isEmpty {
            DisclosureGroup("Paused items (\(draft.excluded.count))") {
              ForEach(draft.excluded.sorted(), id: \.self) { id in
                HStack {
                  Text(id.replacingOccurrences(of: "|", with: " · "))
                    .lineLimit(1).truncationMode(.middle).help(id)
                  Spacer()
                  Button("Resume") { draft.excluded.remove(id) }
                }.padding(.vertical, 3)
              }
              Button("Resume all") { draft.excluded = [] }
            }
          }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10)
      }.frame(height: 310).disabled(!enabled)
      if !state.scheduleError.isEmpty {
        Text(state.scheduleError).foregroundStyle(Color.caution).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack {
        if state.saving { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel") { state.showSchedule = false }.keyboardShortcut(.cancelAction)
        Button(enabled ? "Save schedule" : state.scheduled ? "Disable schedule" : "Save settings") {
          state.schedule(draft, enabled: enabled)
        }.buttonStyle(ActionStyle())
      }
    }.padding(25).frame(width: 510).disabled(state.saving).interactiveDismissDisabled(state.saving)
      .sheetSurface()
  }
}
struct UpdateView: View {
  @State private var showRestore = false
  @State private var showPublishers = false
  @EnvironmentObject var state: UpdateModel
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      let rows = state.visible
      let hidden =
        state.selected.isEmpty || rows.count == state.apps.count
        ? 0 : state.selected.count - rows.lazy.filter { state.selected.contains($0.id) }.count
      HStack {
        Text("App & CLI Updates").heading()
        Spacer()
        if state.busy { ProgressView().controlSize(.small) }
        Button("Restore…") { showRestore = true }.buttonStyle(.bordered).disabled(state.busy)
        Menu("Tools") {
          ForEach(["Refresh Homebrew", "Doctor", "Preview cleanup", "Daily report"], id: \.self) {
            title in Button(title) { state.action(title) }
          }
        }.frame(width: 92).disabled(state.busy)
        if state.checking {
          Button("Cancel check") { state.cancelCheck() }.buttonStyle(.bordered)
        } else {
          Button("Check for updates") { state.check() }.buttonStyle(ActionStyle()).disabled(
            state.busy)
        }
      }
      HStack(spacing: 15) {
        Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(Color.sea)
        VStack(alignment: .leading, spacing: 5) {
          Text(state.scheduled ? "Daily check from noon" : "Daily checks are off").sectionTitle()
          Text(
            state.scheduled
              ? (state.policy.activeSources.isEmpty
                ? (state.policy.refreshBrew
                  ? "Check and refresh Homebrew" : "Report only · no automatic installs")
                : "Auto-install · "
                  + state.policy.activeSources.map(\.rawValue).sorted().joined(separator: ", "))
              : "Check silently, even with Lightning McClean closed."
          ).foregroundStyle(Color.muted)
        }
        Spacer()
        Button("Schedule…") {
          state.scheduleError = ""
          state.showSchedule = true
        }.buttonStyle(.bordered).disabled(
          state.busy)
      }.padding(18).background(Color.selected, in: RoundedRectangle(cornerRadius: 14))
      HStack(spacing: 14) {
        Text("Other sources").fontWeight(.medium)
        Spacer()
        Button("Publisher releases…") { showPublishers = true }
          .help("Choose apps to compare with their public stable releases.")
        Button("App Store updates ↗") {
          NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
        }
      }.foregroundStyle(Color.sea).disabled(state.busy)
      Picker("Source", selection: $state.filter) {
        Text("All (\(state.apps.count))").tag(nil as Source?)
        ForEach(Source.allCases, id: \.self) { src in
          Text("\(src.rawValue) (\(state.counts[src, default: 0]))").tag(Optional(src))
        }
      }.pickerStyle(.segmented).labelsHidden()
      HStack {
        Text(state.message).foregroundStyle(Color.muted).font(.callout).fixedSize(
          horizontal: false, vertical: true)
        Spacer()
        SearchBox(prompt: "Search updates", query: $state.query).frame(width: 185)
      }
      if rows.isEmpty {
        WorkflowState(
          symbol: "arrow.down.circle",
          title: state.busy
            ? "Working…"
            : !state.checked
              ? "Check for updates"
              : state.apps.isEmpty ? "No updates listed" : "No matching updates",
          detail: state.apps.isEmpty
            ? "Checks contact Homebrew, npm and supported app publishers."
            : "Try another source or clear your search.",
          loading: state.busy
        ).panel()
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows) { app in
              HStack(spacing: 12) {
                Toggle(
                  app.name,
                  isOn: Binding(
                    get: { state.selected.contains(app.id) },
                    set: { on in
                      if on { state.selected.insert(app.id) } else { state.selected.remove(app.id) }
                    })
                ).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(app.name)
                VStack(alignment: .leading, spacing: 4) {
                  Text(app.name).fontWeight(.medium)
                  Text(app.source.rawValue).font(.caption).foregroundStyle(Color.muted)
                }
                Spacer()
                Text(app.current).monospacedDigit().foregroundStyle(Color.muted).help(app.current)
                Image(systemName: "arrow.right").foregroundStyle(Color.muted)
                Text(app.latest).monospacedDigit().foregroundStyle(Color.sea).help(app.latest)
                Button {
                  state.exclude(app)
                } label: {
                  Image(
                    systemName: state.policy.excluded.contains(app.id)
                      ? "pause.circle.fill" : "pause.circle")
                }.buttonStyle(TileStyle()).foregroundStyle(Color.sea)
                  .accessibilityLabel(
                    state.policy.excluded.contains(app.id)
                      ? "Allow automatic updates for " + app.name
                      : "Pause automatic updates for " + app.name
                  ).help(
                    state.policy.excluded.contains(app.id)
                      ? "Allow automatic updates" : "Exclude from automatic updates")
              }.lineLimit(1).padding(14).background(
                state.selected.contains(app.id) ? Color.selected : .clear
              ).disabled(state.busy)
              Divider()
            }
          }
        }.listSurface()
      }
      HStack {
        if !state.selected.isEmpty {
          Button("Clear selection") { state.selected = [] }.foregroundStyle(Color.sea).disabled(
            state.busy)
          if hidden > 0 { Text("\(hidden) hidden by filters").foregroundStyle(Color.caution) }
        } else {
          Text("Pause individual automatic updates with the pause icon.").foregroundStyle(
            Color.muted)
        }
        Spacer()
        Button("Review updates (\(state.selected.count))") { state.confirmInstall = true }
          .buttonStyle(ActionStyle()).disabled(state.busy || state.selected.isEmpty)
      }
    }
    .sheet(isPresented: $showPublishers) { VendorUpdates() }
    .sheet(isPresented: $showRestore) { RestoreView().environmentObject(state) }
    .sheet(isPresented: $state.showSchedule) {
      ScheduleSheet(draft: state.policy, enabled: state.scheduled).environmentObject(state)
    }
    .sheet(
      isPresented: Binding(get: { !state.report.isEmpty }, set: { if !$0 { state.report = "" } })
    ) {
      VStack(alignment: .leading, spacing: 18) {
        Text("Maintenance report").sectionTitle()
        ScrollView {
          Text(state.report).textSelection(.enabled).font(.system(size: 12, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        Button("Done") { state.report = "" }.keyboardShortcut(.defaultAction)
      }.frame(width: 560, height: 360).padding(24).sheetSurface()
    }
    .sheet(isPresented: $state.confirmInstall) {
      VStack(alignment: .leading, spacing: 16) {
        Text(
          state.selected.count == 1 ? "Review 1 update" : "Review \(state.selected.count) updates"
        ).sectionTitle()
        Text(
          "Quit affected apps first. Up to five recent signed app backups are kept. Complex casks and CLI packages have no rollback. Dependencies may change. npm lifecycle scripts are skipped."
        )
        .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.muted)
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(state.chosen) { item in
              HStack {
                VStack(alignment: .leading) {
                  Text(item.name).fontWeight(.medium)
                  Text(item.source.rawValue).font(.caption).foregroundStyle(Color.muted)
                }
                Spacer()
                Text(item.current + " → " + item.latest).monospacedDigit().foregroundStyle(
                  Color.sea)
              }.padding(12)
              Divider()
            }
          }
        }.listSurface()
        HStack {
          Spacer()
          Button("Cancel") { state.confirmInstall = false }.keyboardShortcut(.cancelAction)
          Button(state.selected.count == 1 ? "Install update" : "Install updates") {
            state.confirmInstall = false
            state.check(install: true)
          }
          .buttonStyle(ActionStyle()).disabled(state.busy || state.selected.isEmpty)
        }
      }.padding(24).frame(width: 560, height: 430).sheetSurface()
    }
  }
}

struct RestoreView: View {
  @Environment(\.dismiss) var dismiss
  @EnvironmentObject var state: UpdateModel
  @State private var points = [RestorePoint]()
  @State private var loading = true
  @State private var pending: RestorePoint?
  @State private var status = ""
  @State private var busy = false
  func restore(_ point: RestorePoint) {
    busy = true
    MenuSession.shared.operations += 1
    Task {
      defer { MenuSession.shared.operations -= 1 }
      do {
        status = try await Task.detached(priority: .utility) { try Rollback.restore(point) }.value
        state.invalidate()
        state.message = "Check again after restoring an app."
      } catch { status = error.localizedDescription }
      points = await Task.detached(priority: .utility) { Rollback.list() }.value
      busy = false
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Update Rollback").sectionTitle()
      Text(
        "Lightning McClean keeps the last five restore points for signed Sparkle apps and eligible app-only casks. Quit the app before restoring."
      ).fixedSize(horizontal: false, vertical: true)
      ScrollView {
        if points.isEmpty {
          WorkflowState(
            symbol: "clock.arrow.circlepath", title: loading ? "Loading…" : "No restore points yet",
            detail: "Eligible app updates create a local backup before installation.",
            loading: loading)
        }
        ForEach(points) { point in
          HStack {
            VStack(alignment: .leading) {
              Text(point.name + " · " + point.version).fontWeight(.medium)
              Text(point.date.formatted() + " · " + shortPath(point.path)).font(.caption)
                .foregroundStyle(Color.muted)
            }
            Spacer()
            Button("Restore…") { pending = point }
          }.padding(10)
          Divider()
        }
      }.listSurface()
      Text(status).textSelection(.enabled)
      HStack {
        if !points.isEmpty { Button("Show in Finder") { NSWorkspace.shared.open(Rollback.root) } }
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 540, height: 400).disabled(busy).interactiveDismissDisabled(busy)
      .alert(item: $pending) { point in
        Alert(
          title: Text("Restore \(point.name) \(point.version)?"),
          message: Text(
            "The current bundle moves to Trash. App data and Homebrew receipts remain unchanged. Older versions may have security issues or incompatible data. Pause automatic updates to keep this version."
          ), primaryButton: .destructive(Text("Restore")) { restore(point) },
          secondaryButton: .cancel())
      }.sheetSurface().task {
        points = await Task.detached(priority: .utility) { Rollback.list() }.value
        loading = false
      }
  }
}
