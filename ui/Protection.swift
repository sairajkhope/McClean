import SwiftUI

@MainActor final class Protection: ObservableObject {
  @Published var info = "Reading XProtect status…"
  @Published var watching = UserDefaults.standard.bool(forKey: "watchDownloads")
  @Published var message = ""
  @Published var matches: Report?
  private var job: Worker?
  private var last = Date()
  private var directory: DispatchSourceFileSystemObject?
  private var pending: Task<Void, Never>?
  init() {
    refresh()
    if watching { start() }
  }
  func refresh() {
    Task {
      info = await Task.detached {
        let text = ["version", "status"].compactMap { arg -> String? in
          guard let data = try? Tool.run("/usr/bin/xprotect", [arg]) else { return nil }
          return String(decoding: data, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines)
        }
        return text.isEmpty
          ? "XProtect status unavailable on this macOS version." : text.joined(separator: "\n")
      }.value
    }
  }
  func toggle(_ enable: Bool) {
    directory?.cancel()
    directory = nil
    pending?.cancel()
    job?.cancel()
    job = nil
    watching = enable
    message = ""
    if enable { start() }
    UserDefaults.standard.set(watching, forKey: "watchDownloads")
  }
  func start() {
    let path = home.appendingPathComponent("Downloads").path
    let fd = open(path, O_EVTONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else {
      watching = false
      UserDefaults.standard.set(false, forKey: "watchDownloads")
      message = "Cannot watch Downloads. Check permissions."
      return
    }
    last = Date()
    let source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
    source.setEventHandler { [weak self] in
      guard let self, let event = self.directory?.data else { return }
      if !event.intersection([.rename, .delete]).isEmpty {
        self.toggle(false)
        self.message = "Downloads moved. Enable monitoring again."
        return
      }
      self.queue()
    }
    source.setCancelHandler { close(fd) }
    directory = source
    source.resume()
    message = "Watching for new entries in Downloads while McClean is open."
  }
  private func queue() {
    pending?.cancel()
    pending = Task {
      do {
        try await Task.sleep(for: .seconds(4))
        while job != nil { try await Task.sleep(for: .seconds(2)) }
        if watching { scan() }
      } catch {}
    }
  }
  private func scan() {
    let task = Worker()
    job = task
    let now = Date()
    let args = [
      "malware", home.appendingPathComponent("Downloads").path,
      String(Int(last.timeIntervalSince1970) - 5),
    ]
    message = "Checking recent downloads…"
    Task {
      let report = try? await Task.detached(priority: .utility) { try task.run(args) }.value
      guard job === task else { return }
      job = nil
      guard let report else {
        message = "Download scan failed. Check XProtect rules and permissions."
        return
      }
      last = now
      message =
        "Last check \(now.formatted(date:.omitted,time:.standard)) · \(report.visited) scanned · \(report.skipped) skipped"
      if !report.items.isEmpty {
        matches = report
        NSApp.requestUserAttention(.informationalRequest)
      }
    }
  }
}
struct ProtectionOptions: View {
  @EnvironmentObject var guardModel: GuardModel
  @EnvironmentObject var monitor: Protection
  @EnvironmentObject var model: Model
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Image(systemName: "shield.lefthalf.filled").font(.system(size: 28)).foregroundStyle(
          Color.sea)
        VStack(alignment: .leading, spacing: 4) {
          Text("macOS XProtect").fontWeight(.semibold)
          Text(monitor.info).font(.system(size: 12)).foregroundStyle(Color.muted)
        }
        Spacer()
        Toggle("Watch Downloads", isOn: Binding(get: { monitor.watching }, set: monitor.toggle))
          .toggleStyle(.switch).disabled(guardModel.enabled)
      }
      Divider()
      GuardView()
      if !monitor.message.isEmpty {
        Text(monitor.message).font(.callout).foregroundStyle(Color.muted)
      }
      if let report = model.report, let count = report.signatures {
        Text(
          "\(count) YARA rules · \(report.items.count) matches · Skipped files were not assessed."
        ).fontWeight(.medium)
      }
    }.padding(15).panel()
  }
}
