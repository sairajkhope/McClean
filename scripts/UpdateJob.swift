import Foundation

@main struct UpdateJob {
  static func main() {
    if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--snapshot" {
      History.scheduled(CommandLine.arguments[2])
      return
    }
    if CommandLine.arguments.contains("--preview") {
      let (changes, note) = Maintenance.check()
      print(
        "Report only",
        Dictionary(grouping: changes, by: { $0.source.rawValue }).mapValues { $0.count }, note)
      return
    }
    guard DailyJob.enabled, Calendar.current.component(.hour, from: Date()) >= 12 else { return }
    if let attrs = try? FileManager.default.attributesOfItem(atPath: DailyJob.record.path),
      let last = attrs[.modificationDate] as? Date, Calendar.current.isDateInToday(last)
    {
      return
    }
    let policy = UpdatePolicy.load()
    if policy.quiet && QuietTime.reason != nil { return }
    var lines = [Date().formatted()]
    if policy.refreshBrew {
      do {
        let result = try Maintenance.brewTask("Refresh Homebrew")
        lines.append(String(result.prefix(200)))
      } catch { lines.append(error.localizedDescription) }
    }
    guard DailyJob.enabled else { return }
    let (changes, note) = Maintenance.check()
    guard DailyJob.enabled else { return }
    lines.append("\(changes.count) available before updates · " + note)
    lines += changes.map { "\($0.source.rawValue) · \($0.name) · \($0.current) → \($0.latest)" }
    lines.append(Maintenance.install(changes.filter(policy.allows), automatic: true))
    do { try Background.store(Data(lines.joined(separator: "\n").utf8), at: DailyJob.record) } catch
    { exit(1) }
  }
}
