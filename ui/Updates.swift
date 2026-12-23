import SwiftUI

@MainActor final class UpdateModel: ObservableObject {
  @Published var apps = [Change]()
  @Published var selected = Set<String>()
  @Published var busy = false
  @Published var scheduled = DailyJob.enabled
  @Published var message = "Check Homebrew, global npm tools and signed Sparkle feeds."
  @Published var confirmInstall = false
  @Published var showSchedule = false
  @Published var report = ""
  @Published var policy = UpdatePolicy.load()
  @Published var filter: Source?
  var visible: [Change] { apps.filter { filter == nil || $0.source == filter } }
  func check(install: Bool = false) {
    guard !busy else { return }
    let chosen = apps.filter { selected.contains($0.id) }
    busy = true
    message =
      install ? "Updating selected apps. Keep McClean open." : "Checking packages and signed feeds…"
    Task {
      let result = await Task.detached(priority: .utility) { () -> ([Change], String, String) in
        let log = install ? Maintenance.install(chosen, automatic: false) : ""
        let (fresh, note) = Maintenance.check()
        return (fresh, "\(fresh.count) available · " + note, log)
      }.value
      apps = result.0
      message = result.1
      report = result.2
      selected = []
      busy = false
    }
  }
  func action(_ title: String) {
    guard !busy else { return }
    if title == "Daily report" {
      report =
        (try? String(contentsOf: DailyJob.record, encoding: .utf8))
        ?? "No scheduled check has run yet."
      return
    }
    busy = true
    message = title + "…"
    Task {
      report = await Task.detached {
        do { return try Maintenance.brewTask(title) } catch { return error.localizedDescription }
      }.value
      message = "Check again to refresh the list."
      busy = false
    }
  }
  func schedule(_ next: UpdatePolicy, enabled: Bool) {
    do {
      if scheduled && (!enabled || DailyJob.needsMigration) {
        try DailyJob.configure(enable: false)
        scheduled = false
      }
      try next.save()
      policy = next
      if enabled && !scheduled { try DailyJob.configure(enable: true) }
      message = enabled ? "Daily schedule saved." : "Daily schedule is off."
    } catch { message = error.localizedDescription }
    scheduled = DailyJob.enabled
    showSchedule = false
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

struct ScheduleSheet: View {
  @EnvironmentObject var state: UpdateModel
  @State var draft: UpdatePolicy
  @State var enabled: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("Daily maintenance").sectionTitle()
      Toggle("Check once daily from noon while signed in", isOn: $enabled).toggleStyle(.switch)
      Text(
        "The scheduled helper runs with McClean closed, checks vendor feeds and package registries, saves a local report and exits. Keep the app in its current location."
      ).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      Divider()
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
        ForEach([Source.cask, .formula, .sparkle], id: \.self) { src in
          Toggle(
            src == .cask
              ? "Eligible Homebrew apps"
              : src == .formula
                ? "Homebrew core formulae and dependencies" : "Closed, signed Sparkle apps",
            isOn: Binding(
              get: { draft.install.contains(src) },
              set: { on in if on { draft.install.insert(src) } else { draft.install.remove(src) } })
          )
        }
        Text(
          "Leave all boxes unchecked for reports only. Upgrades can affect dependencies and running CLI tools. Global npm changes always need review."
        ).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        if !draft.excluded.isEmpty {
          Button("Clear all exclusions (\(draft.excluded.count))") { draft.excluded = [] }
        }
      }.disabled(!enabled)
      HStack {
        Spacer()
        Button("Cancel") { state.showSchedule = false }.keyboardShortcut(.cancelAction)
        Button(enabled ? "Save Schedule" : "Disable Schedule") {
          state.schedule(draft, enabled: enabled)
        }.buttonStyle(ActionStyle())
      }
    }.padding(25).frame(width: 490).preferredColorScheme(.light)
  }
}
struct UpdateView: View {
  @State private var showRestore = false
  @EnvironmentObject var state: UpdateModel
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("App & CLI Updates").heading()
        Spacer()
        if state.busy { ProgressView().controlSize(.small) }
        Button("Restore…") { showRestore = true }.buttonStyle(.bordered).disabled(state.busy)
        Menu("Tools") {
          ForEach(["Refresh Homebrew", "Doctor", "Preview cleanup", "Daily report"], id: \.self) {
            title in Button(title) { state.action(title) }
          }
          Button("App Store updates…") {
            NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!)
          }
        }.frame(width: 92).disabled(state.busy)
        Button("Check for Updates") { state.check() }.buttonStyle(ActionStyle()).disabled(
          state.busy)
      }
      HStack(spacing: 15) {
        Image(systemName: "clock.arrow.circlepath").font(.title2).foregroundStyle(Color.sea)
        VStack(alignment: .leading, spacing: 5) {
          Text(state.scheduled ? "Daily check from noon" : "Daily checks are off").sectionTitle()
          Text(
            state.scheduled
              ? (state.policy.install.isEmpty
                ? "Report only · no automatic installs"
                : "Auto-install · "
                  + state.policy.install.map(\.rawValue).sorted().joined(separator: ", "))
              : "Check silently, even with McClean closed."
          ).foregroundStyle(Color.muted)
        }
        Spacer()
        Button("Schedule…") { state.showSchedule = true }.buttonStyle(.bordered).disabled(
          state.busy)
      }.padding(18).background(Color(0xe9f8f5), in: RoundedRectangle(cornerRadius: 14))
      Picker("Source", selection: $state.filter) {
        Text("All (\(state.apps.count))").tag(nil as Source?)
        ForEach(Source.allCases, id: \.self) { src in
          Text("\(src.rawValue) (\(state.apps.filter{$0.source==src}.count))").tag(Optional(src))
        }
      }.pickerStyle(.segmented).labelsHidden()
      Text(state.message).foregroundStyle(Color.muted)
      ScrollView {
        LazyVStack(spacing: 0) {
          if state.visible.isEmpty {
            VStack(spacing: 12) {
              Image(systemName: "arrow.down.circle").font(.largeTitle).foregroundStyle(Color.sea)
              Text(state.busy ? "Working…" : "No updates listed").sectionTitle()
              Text("Checks contact Homebrew, npm and supported app publishers.").foregroundStyle(
                Color.muted)
            }.frame(maxWidth: .infinity).padding(.vertical, 54)
          }
          ForEach(state.visible) { app in
            HStack(spacing: 12) {
              Toggle(
                app.name,
                isOn: Binding(
                  get: { state.selected.contains(app.id) },
                  set: { on in
                    if on { state.selected.insert(app.id) } else { state.selected.remove(app.id) }
                  })
              ).labelsHidden().toggleStyle(.checkbox)
              VStack(alignment: .leading, spacing: 4) {
                Text(app.name).fontWeight(.medium)
                Text(app.source.rawValue).font(.caption).foregroundStyle(Color.muted)
              }
              Spacer()
              Text(app.current).foregroundStyle(Color.muted)
              Image(systemName: "arrow.right").foregroundStyle(Color.muted)
              Text(app.latest).foregroundStyle(Color.sea)
              if app.source != .npm {
                Button {
                  state.exclude(app)
                } label: {
                  Image(
                    systemName: state.policy.excluded.contains(app.id)
                      ? "pause.circle.fill" : "pause.circle")
                }.help(
                  state.policy.excluded.contains(app.id)
                    ? "Allow automatic updates" : "Exclude from automatic updates")
              }
            }.lineLimit(1).padding(14).disabled(state.busy)
            Divider()
          }
        }
      }.panel()
      HStack {
        Text("Pause individual automatic updates with the pause icon.").foregroundStyle(Color.muted)
        Spacer()
        Button("Update Selected (\(state.selected.count))") { state.confirmInstall = true }
          .buttonStyle(ActionStyle()).disabled(state.busy || state.selected.isEmpty)
      }
    }
    .sheet(isPresented: $showRestore) { RestoreView().environmentObject(state) }
    .sheet(isPresented: $state.showSchedule) {
      ScheduleSheet(draft: state.policy, enabled: true).environmentObject(state)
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
      }.frame(width: 560, height: 360).padding(24)
    }
    .alert("Install selected updates?", isPresented: $state.confirmInstall) {
      Button("Cancel", role: .cancel) {}
      Button("Install") { state.check(install: true) }
    } message: {
      Text(
        "Quit affected apps first. Up to five recent signed app backups are kept. Complex casks and CLI packages have no rollback. Dependencies may change. npm lifecycle scripts are skipped.\n\n"
          + state.apps.filter { state.selected.contains($0.id) }.map {
            $0.source.rawValue + " · " + $0.name
          }.joined(separator: "\n"))
    }
  }
}

struct RestoreView: View {
  @Environment(\.dismiss) var dismiss
  @EnvironmentObject var state: UpdateModel
  @State private var points = Rollback.list()
  @State private var pending: RestorePoint?
  @State private var status = ""
  @State private var busy = false
  func restore(_ point: RestorePoint) {
    busy = true
    Task {
      do {
        status = try await Task.detached(priority: .utility) { try Rollback.restore(point) }.value
        state.apps = []
        state.selected = []
        state.message = "Check again after restoring an app."
      } catch { status = error.localizedDescription }
      points = Rollback.list()
      busy = false
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Update Rollback").sectionTitle()
      Text(
        "McClean keeps the last five restore points for signed Sparkle apps and eligible app-only casks. Quit the app before restoring."
      ).fixedSize(horizontal: false, vertical: true)
      ScrollView {
        if points.isEmpty { Text("No restore points yet").padding(44).foregroundStyle(Color.muted) }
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
      }.panel()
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
      }.preferredColorScheme(.light)
  }
}
