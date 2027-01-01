import SwiftUI

// Only the fixed tmutil invocations below can run in the app. Administrative
// tasks stop at a command preview and require the user to run it in Terminal.
enum LocalSnapshots {
  enum Target: Int, CaseIterable {
    case one = 1
    case five = 5
    case ten = 10
    var arguments: [String] {
      ["thinlocalsnapshots", "/", String(Int64(rawValue) * 1_000_000_000), "1"]
    }
  }

  enum Request: Equatable {
    case list
    case thin(Target)

    var arguments: [String] {
      switch self {
      case .list: ["listlocalsnapshotdates", "/"]
      case .thin(let amount): amount.arguments
      }
    }
  }

  static let utility = "/usr/bin/tmutil"

  static func parse(_ data: Data) throws -> [String] {
    let unreadable = ToolError("Couldn’t read the snapshot list. Check Disk Utility.")
    guard data.count < 128 * 1024, let text = String(data: data, encoding: .utf8) else {
      throw unreadable
    }
    var lines = text.split(whereSeparator: \.isNewline).map {
      $0.trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
    guard let first = lines.first else { throw unreadable }
    if first.hasSuffix(":") {
      guard first.hasPrefix("Snapshot dates for disk ") else { throw unreadable }
      lines.removeFirst()
    }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "yyyy-MM-dd-HHmmss"
    format.isLenient = false
    guard lines.count <= 2048,
      lines.allSatisfy({ value in
        guard value.utf8.count == 17, let date = format.date(from: value) else { return false }
        return format.string(from: date) == value
      })
    else { throw unreadable }
    return lines.sorted(by: >)
  }

  static func perform(_ request: Request) throws -> Data {
    do {
      return try Tool.run(utility, request.arguments, timeout: request == .list ? 10 : 60)
    } catch {
      throw ToolError(
        request == .list
          ? "Can’t list local snapshots. Review them in Disk Utility."
          : "The request failed or timed out. Refresh before retrying. You can also use Disk Utility."
      )
    }
  }

  static func thin(
    _ amount: Target, expected: [String], run: (Request) throws -> Data = perform
  ) throws {
    guard !expected.isEmpty, try parse(run(.list)) == expected else {
      throw ToolError("The snapshot list changed. Refresh and review it again.")
    }
    _ = try run(.thin(amount))
  }
}

enum AdminPreview: CaseIterable, Hashable {
  case dns, daily, weekly, monthly

  var command: String {
    switch self {
    case .dns:
      "/usr/bin/sudo /usr/bin/dscacheutil -flushcache && /usr/bin/sudo /usr/bin/killall -HUP mDNSResponder"
    case .daily: "/usr/bin/sudo /usr/sbin/periodic daily"
    case .weekly: "/usr/bin/sudo /usr/sbin/periodic weekly"
    case .monthly: "/usr/bin/sudo /usr/sbin/periodic monthly"
    }
  }

  func supported(by executable: (String) -> Bool) -> Bool {
    guard executable("/usr/bin/sudo") else { return false }
    if self == .dns {
      return executable("/usr/bin/dscacheutil") && executable("/usr/bin/killall")
    }
    return executable("/usr/sbin/periodic")
  }
}

struct SystemCare: View {
  @Environment(\.dismiss) private var dismiss
  @State private var tab = 0
  @State private var interval = AdminPreview.daily
  @State private var dates: [String]?
  @State private var amount = LocalSnapshots.Target.one
  @State private var confirm = false
  @State private var busy = false
  @State private var status = ""
  @State private var warning = false

  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text("System maintenance").sectionTitle()
      Picker("Tool", selection: $tab) {
        Text("Local snapshots").tag(0)
        Text("DNS cache").tag(1)
        Text("Periodic tasks").tag(2)
      }.labelsHidden().pickerStyle(.segmented).disabled(busy)
      if tab == 0 { snapshots } else { administration(tab == 1 ? .dns : interval) }
      Spacer(minLength: 0)
      HStack(spacing: 12) {
        if busy { ProgressView().controlSize(.small) }
        Text(status).font(.callout).foregroundStyle(warning ? Color.caution : Color.sea)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
          .buttonStyle(.bordered).disabled(busy)
      }
    }.padding(24).frame(width: 554, height: 490).sheetSurface()
      .interactiveDismissDisabled(busy)
      .onChange(of: tab) { status = "" }
      .onChange(of: interval) { status = "" }
      .alert("Thin local backups?", isPresented: $confirm) {
        Button("Cancel", role: .cancel) {}
        Button("Request thinning", role: .destructive) { refresh(thin: amount) }
      } message: {
        Text(
          "Time Machine will choose which local restore points to remove while trying to free \(amount.rawValue) GB. This cannot be undone. Make sure an external backup is current."
        )
      }
  }

  private var snapshots: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(
        "Time Machine keeps local restore points on your startup disk. macOS usually reclaims space as needed. These are separate from Storage Time Machine reports."
      )
      .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      HStack {
        Text(dates.map { "\($0.count) local snapshots" } ?? "Startup disk")
          .fontWeight(.semibold)
        Spacer()
        Button(dates == nil ? "Check snapshots" : "Refresh") { refresh() }.buttonStyle(.bordered)
      }
      if let dates, !dates.isEmpty {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(dates.indices, id: \.self) { i in
              let value = dates[i]
              HStack {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(Color.sea)
                Text(String(value.prefix(10)))
                Spacer()
                Text(
                  "\(value.dropFirst(11).prefix(2)):\(value.suffix(4).prefix(2)):\(value.suffix(2))"
                )
                .foregroundStyle(Color.muted)
              }.monospacedDigit().padding(.horizontal, 12).padding(.vertical, 8)
              Divider()
            }
          }
        }.listSurface()
        HStack {
          Picker("Space target", selection: $amount) {
            ForEach(LocalSnapshots.Target.allCases, id: \.rawValue) { n in
              Text("\(n.rawValue) GB").tag(n)
            }
          }.frame(width: 194)
          Spacer()
          Button("Review thinning…") { confirm = true }.buttonStyle(.bordered)
        }
      } else {
        WorkflowState(
          symbol: "clock.arrow.circlepath",
          title: dates == nil ? "Check for local backups" : "No local snapshots found",
          detail: dates == nil ? "Checking only reads snapshot dates." : "No action needed."
        ).panel()
      }
      HStack(spacing: 12) {
        Text(
          "For individual snapshots, choose View → Show APFS Snapshots in Disk Utility. Select the data volume."
        )
        .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button("Disk Utility ↗") { launch(terminal: false) }.buttonStyle(.bordered)
      }
    }.disabled(busy)
  }

  @ViewBuilder private func administration(_ task: AdminPreview) -> some View {
    if !task.supported(by: FileManager.default.isExecutableFile(atPath:)) {
      WorkflowState(
        symbol: "calendar",
        title: task == .dns ? "DNS utilities unavailable" : "Periodic scripts unavailable",
        detail: task == .dns
          ? "One or more system tools are missing on this Mac."
          : "This Mac doesn’t include the periodic utility. No manual action is needed."
      ).panel()
    } else {
      VStack(alignment: .leading, spacing: 15) {
        Text(task == .dns ? "Refresh name lookups" : "Run a maintenance schedule").sectionTitle()
        Text(
          task == .dns
            ? "Use only for stale network lookups. This clears the directory service cache and requests a DNS refresh. Some lookups may be slower while caches refill."
            : "macOS normally handles these jobs. The selected scripts may rotate logs or permanently remove old temporary files. Check the schedule before continuing."
        )
        .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        if task != .dns {
          Picker("Schedule", selection: $interval) {
            Text("Daily").tag(AdminPreview.daily)
            Text("Weekly").tag(AdminPreview.weekly)
            Text("Monthly").tag(AdminPreview.monthly)
          }.pickerStyle(.segmented).labelsHidden()
        }
        Text(task.command).font(.system(size: 12, design: .monospaced))
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading).padding(14).panel()
        Text(
          "Review this command, then paste and run it in Terminal with administrator access. Lightning McClean never sees your password."
        )
        .font(.callout).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
        Button("Copy and Open Terminal ↗") {
          let board = NSPasteboard.general
          board.clearContents()
          guard board.setString(task.command, forType: .string) else {
            warning = true
            status = "Couldn’t copy the command."
            return
          }
          launch(terminal: true)
        }.buttonStyle(ActionStyle())
      }
    }
  }

  private func launch(terminal: Bool) {
    let name = terminal ? "Terminal" : "Disk Utility"
    let url = URL(fileURLWithPath: "/System/Applications/Utilities/\(name).app")
    Task {
      do {
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
        warning = false
        status = terminal ? "Command copied. No command was run." : ""
      } catch {
        warning = true
        status = "Couldn’t open \(name). Open it from Applications → Utilities."
      }
    }
  }

  private func refresh(thin: LocalSnapshots.Target? = nil) {
    guard !busy else { return }
    let expected = dates ?? []
    busy = true
    warning = false
    status = thin == nil ? "Checking snapshots…" : "Waiting for Time Machine…"
    Task {
      defer { busy = false }
      do {
        let latest = try await Task.detached(priority: .utility) {
          if let thin { try LocalSnapshots.thin(thin, expected: expected) }
          return try LocalSnapshots.parse(LocalSnapshots.perform(.list))
        }.value
        dates = latest
        status = thin == nil ? "" : "Request completed. Space reclaimed can vary."
      } catch {
        dates = nil
        status = error.localizedDescription
        warning = true
      }
    }
  }
}
