import Foundation

@main struct UpdateJob {
  static func main() {
    guard let mode = UpdateInvocation(Array(CommandLine.arguments.dropFirst())) else { exit(2) }
    switch mode {
    case .snapshot(let path): History.scheduled(path)
    case .standaloneJSON:
      do {
        let report = try Maintenance.checkStandalone(managed: Maintenance.caskInventory())
        FileHandle.standardOutput.write(try report.json())
      } catch {
        print(#"{"checked":0,"failed":1,"items":[]}"#)
        exit(1)
      }
    case .preview:
      let (changes, note) = Maintenance.check()
      print(
        "Report only",
        Dictionary(grouping: changes, by: { $0.source.rawValue }).mapValues { $0.count }, note)
    case .scheduled:
      guard DailyJob.authorized, Calendar.current.component(.hour, from: Date()) >= 12 else {
        return
      }
      do { try Maintenance.exclusive(run) } catch { exit(1) }
    }
  }

  static func current() -> UpdatePolicy? {
    guard DailyJob.authorized else { return nil }
    let policy = UpdatePolicy.load()
    guard !policy.quiet || QuietTime.reason == nil else { return nil }
    return policy
  }

  static func run() throws {
    if let attrs = try? FileManager.default.attributesOfItem(atPath: DailyJob.record.path),
      let last = attrs[.modificationDate] as? Date, Calendar.current.isDateInToday(last)
    {
      return
    }
    guard var policy = current() else { return }
    var report = DailyReport { try Background.store($0, at: DailyJob.record) }
    if policy.refreshBrew, current()?.refreshBrew == true {
      try report.checkpoint("Refreshing Homebrew…")
      do {
        guard let brew = Updates.brew else { throw Maintenance.review }
        _ = try Tool.run(brew, ["update"], brew: true, timeout: 300)
        report.entries.append("Homebrew refreshed.")
      } catch {
        policy.install.subtract([.cask, .formula])
        report.entries.append("Homebrew refresh failed. Its upgrades are paused for this run.")
      }
    }
    guard DailyJob.authorized else { return }
    let (changes, note) = Maintenance.check()
    try report.process(changes, note: note, initial: policy, current: current) {
      change, authorize in
      Maintenance.apply(change, automatic: true, authorize: authorize)
    }
  }
}
