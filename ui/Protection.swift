import SwiftUI

@MainActor final class Protection: ObservableObject {
  @Published var info = "Reading XProtect status…"
  @Published var watching = UserDefaults.standard.bool(forKey: "watchDownloads")
  @Published var message = ""
  @Published var matches: Report?
  // A fresh consent is required each session, even if watching is persistent.
  @Published private(set) var autoSince: Date?
  @Published private(set) var isolated = 0
  private var isolation: Task<Set<String>, Never>?

  func automatic(_ enabled: Bool) {
    isolation?.cancel()
    autoSince = enabled && watching ? Date() : nil
  }
  private func process(_ findings: [Item], since: Date) async -> Set<String> {
    let work = Task.detached(priority: .utility) {
      var held = Set<String>()
      func allowed(_ path: String) -> Bool {
        let rules = UserDefaults.standard.stringArray(forKey: CleanupExclusions.preference) ?? []
        return !Task.isCancelled && !CleanupExclusions(rules).blocks(path)
      }
      for item in findings.prefix(4) {
        guard !Task.isCancelled else { break }
        let rules = UserDefaults.standard.stringArray(forKey: CleanupExclusions.preference) ?? []
        if (try? Quarantine.shared.isolate(
          item, exclusions: CleanupExclusions(rules), since: since,
          stillAllowed: { allowed(item.path) })) != nil
        {
          held.insert(item.id)
        }
      }
      return held
    }
    isolation = work
    let held = await work.value
    isolated += held.count
    return held
  }

  private var job: Worker?
  private var last = Date()
  private var directory: DispatchSourceFileSystemObject?
  private var pending: Task<Void, Never>?
  @Published private(set) var refreshing = false
  private var rescanRequested = false
  init() {
    if watching && Background.enabled(Background.guardLabel) { toggle(false) }
    if watching { start() }
  }
  func refresh() {
    guard !refreshing else { return }
    refreshing = true
    Task {
      defer { refreshing = false }
      info = await Task.detached(priority: .utility) {
        let text = ["version", "status"].compactMap { arg -> String? in
          guard let data = try? Tool.run("/usr/bin/xprotect", [arg], timeout: 10) else {
            return nil
          }
          return String(decoding: data, as: UTF8.self).trimmingCharacters(
            in: .whitespacesAndNewlines)
        }
        return text.isEmpty
          ? "XProtect status unavailable on this macOS version." : text.joined(separator: "\n")
      }.value
    }
  }
  func toggle(_ enable: Bool) {
    automatic(false)
    directory?.cancel()
    directory = nil
    pending?.cancel()
    rescanRequested = false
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
    message = "Watching for new entries in Downloads while Lightning McClean is open."
  }
  private func queue() {
    pending?.cancel()
    pending = Task {
      do {
        try await Task.sleep(for: .seconds(4))
        guard watching else { return }
        if job == nil { scan() } else { rescanRequested = true }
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
      // Keep the worker reserved through isolation so another notification
      // queues a follow-up scan instead of processing the same file twice.
      var held = Set<String>()
      if let found = report?.items, !found.isEmpty, let autoSince {
        held = await process(found, since: autoSince)
      }
      guard job === task else { return }
      isolation = nil
      job = nil
      defer {
        if rescanRequested && watching {
          rescanRequested = false
          scan()
        }
      }
      guard let report else {
        message = "Download scan failed. Check XProtect rules and permissions."
        return
      }
      last = now
      message =
        "Last check \(now.formatted(date:.omitted,time:.standard)) · \(report.visited) scanned · \(report.skipped) skipped"
      if !report.items.isEmpty {
        var next = report
        var seen = held
        next.items = report.items.filter { seen.insert($0.id).inserted }
        // Preserve prior alerts through later batches without unbounded growth.
        for old in matches?.items ?? [] {
          if next.items.count >= 100 { break }
          if seen.insert(old.id).inserted { next.items.append(old) }
        }
        matches = next.items.isEmpty ? nil : next
        NSApp.requestUserAttention(.informationalRequest)
      }
    }
  }
}
struct ProtectionOptions: View {
  @EnvironmentObject var guardModel: GuardModel
  @EnvironmentObject var monitor: Protection
  @EnvironmentObject var model: Model
  @State private var consent = false
  @State private var quarantine = false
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
        Button("Quarantine…") { quarantine = true }.buttonStyle(.bordered)
          .disabled(model.working || model.scanning)
          .sheet(isPresented: $quarantine) { QuarantineView() }
        Button {
          monitor.refresh()
        } label: {
          Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
        }.buttonStyle(TileStyle()).disabled(monitor.refreshing)
          .accessibilityLabel("Refresh XProtect status").help("Refresh XProtect status")
        Toggle("Watch Downloads", isOn: Binding(get: { monitor.watching }, set: monitor.toggle))
          .toggleStyle(.switch).disabled(guardModel.enabled || guardModel.changing)
      }
      if monitor.watching {
        HStack {
          Toggle(
            "Auto-isolate new downloads this session",
            isOn: Binding(
              get: { monitor.autoSince != nil },
              set: { if $0 { consent = true } else { monitor.automatic(false) } }
            )
          ).toggleStyle(.switch).disabled(guardModel.changing)
          Spacer()
          if monitor.isolated > 0 {
            Text("\(monitor.isolated) isolated this session").font(.callout).foregroundStyle(
              Color.sea)
          }
        }.alert("Automatically quarantine new matches?", isPresented: $consent) {
          Button("Cancel", role: .cancel) {}
          Button("Enable for this session") { monitor.automatic(true) }
        } message: {
          Text(
            "Only new matching files directly in Downloads can move automatically. Rules can misidentify safe files. An archive match moves the entire archive. Exclusions stay protected. Restore from Quarantine with owner-only, non-executable permissions."
          )
        }
      }
      Divider()
      GuardView()
      if !monitor.message.isEmpty {
        Text(monitor.message).font(.callout).foregroundStyle(Color.muted)
      }
      if let report = model.report, let count = report.signatures {
        Text(
          "\(count) YARA rules · \(report.items.count) matches · Skips include partially checked archives."
        ).fontWeight(.medium)
      }
    }.padding(15).panel().onAppear { monitor.refresh() }
  }
}
