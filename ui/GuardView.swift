import Combine
import SwiftUI

@MainActor final class GuardModel: ObservableObject {
  @Published var enabled = Background.enabled(Background.guardLabel)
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
    }
    guard enabled else {
      message = "Monitor executable files, scripts, installers and Downloads while signed in."
      return
    }
    if let data = try? Data(contentsOf: Background.guardState),
      let state = try? JSONDecoder().decode(GuardStatus.self, from: data)
    {
      message =
        (Date().timeIntervalSince(state.last) > 150 ? "No recent heartbeat · " : "")
        + "\(state.scanned) scanned · \(state.skipped) skipped · \(state.dropped) event gaps · \(state.errors) errors"
    } else {
      message = "Waiting for monitor…"
    }
  }
  func set(_ next: Bool) {
    do {
      try Background.configure(
        Background.guardLabel, "file-monitor", enable: next,
        settings: ["RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 30])
      error = ""
    } catch { self.error = error.localizedDescription }
    enabled = Background.enabled(Background.guardLabel)
    refresh()
  }
}
struct GuardView: View {
  @Environment(\.scenePhase) var phase
  @EnvironmentObject var guardModel: GuardModel
  @EnvironmentObject var protection: Protection
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Toggle(
        "Background file monitor",
        isOn: Binding(
          get: { guardModel.enabled },
          set: { if $0 { guardModel.confirm = true } else { guardModel.set(false) } })
      ).toggleStyle(.switch).fontWeight(.medium)
      Text(guardModel.error.isEmpty ? guardModel.message : guardModel.error).font(.callout)
        .foregroundStyle(Color.muted)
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
      Button("Enable") {
        guardModel.set(true)
        if guardModel.enabled && protection.watching { protection.toggle(false) }
      }
    } message: {
      Text(
        "A user launch agent watches the startup disk while signed in, including when McClean is closed. It checks eligible files up to 256 MiB against local rules. Matches are stored locally and open McClean for review. Disable before moving the app."
      )
    }
  }
}
struct GuardBanner: View {
  @EnvironmentObject var guardModel: GuardModel
  var body: some View {
    Group {
      if !guardModel.findings.isEmpty {
        Button("Review \(guardModel.findings.count) background matches") { guardModel.show = true }
          .buttonStyle(ActionStyle(color: Color(0xa44018))).padding()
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
          ForEach(guardModel.findings) { entry in
            HStack {
              VStack(alignment: .leading, spacing: 5) {
                Text(entry.kind).fontWeight(.medium)
                Text(entry.path).textSelection(.enabled)
              }
              Spacer()
              Button("Reveal") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: entry.path)])
              }
            }.padding(10)
          }
        }
        HStack {
          Button("Clear match history") {
            do {
              try Background.store(Data("[]".utf8), at: Background.alerts)
              guardModel.findings = []
              guardModel.show = false
            } catch { guardModel.error = error.localizedDescription }
          }
          Spacer()
          Button("Done") { guardModel.show = false }
        }
      }.frame(width: 560, height: 340).padding(24)
    }
  }
}
