import SwiftUI

struct Companion: View {
  @ObservedObject var model: Model
  @ObservedObject var monitor: GuardModel
  @ObservedObject var updates: UpdateModel
  @StateObject private var stats = Stats()
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismiss) private var dismiss
  @State private var report = ""
  func go(_ page: Page) {
    dismiss()
    if !model.confirm && !model.showAbout && !updates.showSchedule && !updates.confirmInstall {
      model.go(page)
    }
    openWindow(id: "main")
    NSApp.activate(ignoringOtherApps: true)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("McClean").sectionTitle()
        Spacer()
        Button("Open") { go(.home) }
      }
      ForEach(stats.readings) { item in
        VStack(spacing: 6) {
          HStack {
            Image(systemName: item.symbol).foregroundStyle(item.tint)
            Text(item.id)
            Spacer()
            Text(
              item.id == "CPU"
                ? (stats.samples.isEmpty
                  ? "Sampling…" : item.fraction.formatted(.percent.precision(.fractionLength(0))))
                : item.note
            ).monospacedDigit()
          }
          ProgressView(value: min(1, max(0, item.fraction))).tint(item.tint)
        }
      }
      if let disk = stats.readings.first, disk.fraction > 0.9 {
        Button("Low free space · Review storage") { go(.space) }.foregroundStyle(.orange)
      }
      if !monitor.findings.isEmpty {
        Button("Review \(monitor.findings.count) protection matches") {
          go(.malware)
          monitor.show = true
        }.foregroundStyle(.orange)
      }
      if !report.isEmpty {
        Button(report) {
          go(.updates)
          updates.action("Daily report")
        }.lineLimit(2).foregroundStyle(Color.sea)
      }
      Divider()
      ForEach([Page.developer, .history, .updates, .battery, .privacy, .malware], id: \.self) {
        page in
        Button {
          go(page)
        } label: {
          HStack {
            Image(systemName: page.symbol).frame(width: 18).foregroundStyle(Color.sea)
            Text(page.rawValue)
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.muted)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      Divider()
      Button("Quit McClean") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }.frame(width: 265).padding(18).task {
      monitor.refresh()
      if let text = try? String(contentsOf: DailyJob.record, encoding: .utf8),
        let count = text.split(separator: "\n").first(where: {
          $0.contains(" available before updates")
        })?.split(separator: " ").first,
        let n = Int(count)
      {
        report = "Last check · \(n) updates found · Review"
      } else {
        report = ""
      }
      stats.refresh()
      try? await Task.sleep(for: .milliseconds(500))
      if !Task.isCancelled { stats.refresh() }
    }
  }
}
