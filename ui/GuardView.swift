import Combine
import SwiftUI

@MainActor final class GuardModel: ObservableObject {
  @Published var enabled = Background.enabled(Background.guardLabel)
  @Published private(set) var changing = false
  @Published var message = ""
  @Published var findings = [Finding]()
  @Published var confirm = false
  @Published var show = false
  @Published var error = ""
  init() { refresh() }
  func refresh() {
    if let data = try? Data(contentsOf: Background.alerts),
      let alerts = try? JSONDecoder().decode([Finding].self, from: data)
    {
      findings = alerts
    } else if !FileManager.default.fileExists(atPath: Background.alerts.path) {
      findings = []
    }
    guard enabled else {
      message = "Choose focused monitoring or check all file types while signed in."
      return
    }
    if let data = try? Data(contentsOf: Background.guardState),
      let state = try? JSONDecoder().decode(GuardStatus.self, from: data)
    {
      message =
        (Date().timeIntervalSince(state.last) > 150 ? "No recent heartbeat · " : "")
        + (state.expanded == true ? "All file types · " : "Focused · ")
        + "\(state.scanned) scanned · \(state.skipped) skipped · \(state.dropped) event gaps · \(state.errors) errors"
    } else {
      message = "Waiting for monitor…"
    }
  }
  func set(_ next: Bool, expanded: Bool = false) {
    guard !changing, enabled != next else { return }
    changing = true
    error = ""
    Task {
      do {
        try await Task.detached(priority: .utility) {
          try Background.configure(
            Background.guardLabel, "file-monitor", enable: next,
            settings: ["RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 30],
            arguments: expanded ? ["--all-files"] : [])
        }.value
      } catch { self.error = error.localizedDescription }
      enabled = Background.enabled(Background.guardLabel)
      changing = false
      refresh()
    }
  }
}
struct GuardView: View {
  @Environment(\.scenePhase) var phase
  @EnvironmentObject var guardModel: GuardModel
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Toggle(
        "Background file monitor",
        isOn: Binding(
          get: { guardModel.enabled },
          set: { if $0 { guardModel.confirm = true } else { guardModel.set(false) } })
      ).toggleStyle(.switch).fontWeight(.medium).disabled(guardModel.changing)
      Text(
        guardModel.changing
          ? "Updating monitor…" : guardModel.error.isEmpty ? guardModel.message : guardModel.error
      ).font(.callout)
        .foregroundStyle(guardModel.error.isEmpty ? Color.muted : Color.caution)
      Text("Scans accessible changes after writes. It cannot block execution.").font(.callout)
        .foregroundStyle(Color.muted)
    }.task(id: phase == .active && guardModel.enabled) {
      guardModel.refresh()
      while phase == .active && guardModel.enabled && !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(15)) } catch { return }
        guardModel.refresh()
      }
    }
    .alert("Enable background monitoring?", isPresented: $guardModel.confirm) {
      Button("Cancel", role: .cancel) {}
      Button("Focused") { guardModel.set(true) }
      Button("All File Types") { guardModel.set(true, expanded: true) }
    } message: {
      Text(
        "Focused checks Downloads, executables, scripts, installers and common document types. All File Types also checks other accessible files and may use more CPU during builds.\n\nA login job checks changes up to 256 MiB while signed in, even when the app is closed. Matches are stored locally and open the app for review. Disable before moving the app."
      )
    }
  }
}
struct GuardBanner: View {
  @EnvironmentObject var guardModel: GuardModel
  @State private var clear = false
  var body: some View {
    HStack(spacing: 0) {
      if !guardModel.findings.isEmpty {
        Button("Review \(guardModel.findings.count) background matches") { guardModel.show = true }
          .buttonStyle(ActionStyle(color: .caution)).padding()
      }
    }.onReceive(
      DistributedNotificationCenter.default().publisher(
        for: Notification.Name("org.mcclean.findings"))
    ) { _ in
      guardModel.refresh()
      NSApp.requestUserAttention(.informationalRequest)
    }
    .sheet(isPresented: $guardModel.show) {
      VStack(alignment: .leading, spacing: 15) {
        Text("Background matches").sectionTitle()
        Text(
          "Do not open suspicious files. Rescan the containing folder to review and move a file to Trash."
        ).fixedSize(horizontal: false, vertical: true)
        ScrollView {
          LazyVStack {
            ForEach(guardModel.findings) { entry in
              HStack {
                VStack(alignment: .leading, spacing: 5) {
                  Text(entry.kind).fontWeight(.medium)
                  Text(entry.path).textSelection(.enabled)
                }
                Spacer()
                RevealButton(url: URL(fileURLWithPath: entry.path))
              }.padding(10)
            }
          }
        }.listSurface()
        if !guardModel.error.isEmpty { Text(guardModel.error).foregroundStyle(Color.caution) }
        HStack {
          Button("Clear match history…") { clear = true }
            .alert("Clear all recorded matches?", isPresented: $clear) {
              Button("Cancel", role: .cancel) {}
              Button("Clear History", role: .destructive) {
                do {
                  try Background.store(Data("[]".utf8), at: Background.alerts)
                  guardModel.findings = []
                  guardModel.show = false
                } catch { guardModel.error = error.localizedDescription }
              }
            } message: {
              Text("Files on disk will stay in place.")
            }
          Spacer()
          Button("Done") { guardModel.show = false }.buttonStyle(ActionStyle()).keyboardShortcut(
            .defaultAction)
        }
      }.frame(width: 560, height: 340).padding(24).sheetSurface()
    }
  }
}
