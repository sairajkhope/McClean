// Test entry point, never shipped. No login items, preferences, installs or cloud writes.
import SwiftUI

@main struct Bench: App {
  @StateObject private var model = Model()
  @StateObject private var monitor = GuardModel()
  @StateObject private var updates = UpdateModel()
  init() {
    let args = CommandLine.arguments
    if args.count == 3 {
      do {
        let folder = URL(fileURLWithPath: args[1])
        let result = try History.capture(folder.path)
        try History.save(result, at: URL(fileURLWithPath: args[2]))
        guard result.summary.skipped == 0 else { exit(2) }
        exit(0)
      } catch { exit(1) }
    }
    NSApplication.shared.setActivationPolicy(.accessory)
  }
  var body: some Scene {
    MenuBarExtra("Lightning McClean Benchmark", systemImage: "speedometer") {
      Companion(model: model, monitor: monitor, updates: updates)
    }.menuBarExtraStyle(.window)
  }
}
