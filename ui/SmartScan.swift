import SwiftUI

// Hold only the current run. Never add byte counts across inventories: a large
// installer could also be a duplicate or a protection finding.
struct SmartPlan {
  static let local: [Page] = [.smart, .duplicates, .malware, .monitor]
  var reports: [Page: Report] = [:]
  var failures: [Page: String] = [:]
  var active: Page?
  var detail: Page?
  var skipped = Set<Page>()
  var stopped = false
  var blockers: Int?
  var cleanupBytes: Int64 = 0
  var duplicateGroups = 0

  mutating func record(_ result: Report, for step: Page) {
    reports[step] = result
    if step == .smart { cleanupBytes = result.items.total }
    if step == .duplicates { duplicateGroups = Set(result.items.lazy.compactMap(\.group)).count }
  }

  mutating func cancel() {
    stopped = true
    active = nil
  }

  mutating func remove(_ paths: Set<String>) {
    for key in Array(reports.keys) {
      guard var current = reports[key], current.items.contains(where: { paths.contains($0.path) })
      else { continue }
      current.items.removeAll { paths.contains($0.path) }
      if key == .duplicates {
        var counts = [String: Int]()
        for item in current.items { if let group = item.group { counts[group, default: 0] += 1 } }
        current.items.removeAll { counts[$0.group ?? "", default: 0] < 2 }
      }
      record(current, for: key)
    }
  }
}

extension Model {
  func startSmart(
    load:
      @escaping @Sendable (Worker, [String], @escaping @Sendable (Int) -> Void) throws -> Report = {
        try $0.run($1, progress: $2)
      },
    power: @escaping @Sendable () throws -> Int = {
      try PowerReport.load(overnight: false).blockers.count
    }
  ) {
    guard page == .smart, !working, !confirm, smartTask == nil else { return }
    resetSelection()
    resetFilters()
    report = nil
    receipt = nil
    smart = SmartPlan()
    scanning = true
    let downloads = home.appendingPathComponent("Downloads").path
    smartTask = Task { [self] in
      for step in SmartPlan.local {
        guard !Task.isCancelled else { return }
        let current = Worker()
        worker = current
        smart.active = step
        visited = 0
        let args = step == .smart ? ["smart"] : [step.command, downloads]
        do {
          if step == .monitor {
            let count = try await Task.detached(priority: .utility) { try power() }.value
            guard !Task.isCancelled else { return }
            smart.blockers = count
          } else {
            let progress: @Sendable (Int) -> Void = { [weak self] count in
              Task { @MainActor in
                if self?.worker === current { self?.visited = count }
              }
            }
            let result = try await Task.detached(priority: .utility) {
              try load(current, args, progress)
            }.value
            guard !Task.isCancelled else { return }
            if !smart.skipped.contains(step) {
              smart.record(result, for: step)
            }
          }
        } catch {
          guard !Task.isCancelled else { return }
          if !smart.skipped.contains(step) {
            smart.failures[step] =
              step == .malware
              ? "Check Downloads permissions and local XProtect rules."
              : "Couldn’t complete this check. Try the individual tool."
          }
        }
        worker = nil
      }
      if includeUpdateCheck, let service = updateService, !service.busy {
        smart.active = .updates
        service.check()
        while service.busy {
          do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
        guard !Task.isCancelled else { return }
      }
      smart.active = nil
      visited = 0
      scanning = false
      smartTask = nil
      if smart.reports[.smart] != nil {
        lastScan = Date()
        exclusionDefaults.set(lastScan, forKey: "lastScan")
      }
    }
  }

  func skipSmartStep() {
    guard let step = smart.active, [.smart, .duplicates, .malware].contains(step) else { return }
    smart.skipped.insert(step)
    worker?.cancel()
  }

  func showSmart(_ step: Page?) {
    guard !scanning, !working, !confirm else { return }
    resetSelection()
    resetFilters()
    receipt = nil
    smart.detail = step
    report = step.flatMap { smart.reports[$0] }
  }
}

struct SmartScreen: View {
  @EnvironmentObject var model: Model
  @EnvironmentObject var updates: UpdateModel
  @State private var maintenance = false
  private var plan: SmartPlan { model.smart }
  private func title(_ step: Page) -> String {
    switch step {
    case .smart: "Cleanup"
    case .monitor: "Maintenance"
    default: step.rawValue
    }
  }
  private func note(_ step: Page) -> String {
    if plan.active == step {
      if step == .updates { return updates.message }
      return model.visited > 0 ? "\(model.visited.formatted())+ checked" : "Checking…"
    }
    if let failure = plan.failures[step] { return failure }
    if plan.skipped.contains(step) { return "Skipped" }
    if let report = plan.reports[step] {
      let skipped = report.skipped > 0 ? " · \(report.skipped.formatted()) skipped" : ""
      let scope = "\(report.visited.formatted()) checked" + skipped
      switch step {
      case .malware:
        let count = report.items.count
        let result = count == 1 ? "1 possible match" : "\(count.formatted()) possible matches"
        return "\(result) · \(scope)"
      case .duplicates:
        let copies = plan.duplicateGroups
        return copies == 1 ? "1 group · \(scope)" : "\(copies.formatted()) groups · \(scope)"
      default: return "\(size(plan.cleanupBytes)) to review · \(scope)"
      }
    }
    if step == .monitor, let count = plan.blockers {
      if count == 0 { return "No active sleep blockers reported" }
      return count == 1 ? "1 active sleep blocker" : "\(count.formatted()) active sleep blockers"
    }
    if step == .updates {
      if updates.busy || updates.checked { return updates.message }
      if !model.scanning { return "Optional · Uses package registries and app publishers" }
      return model.includeUpdateCheck
        ? "Queued after local checks" : "Optional · Uses package registries and app publishers"
    }
    return plan.stopped ? "Canceled" : "Waiting"
  }

  @ViewBuilder private func action(_ step: Page) -> some View {
    if model.scanning {
      if plan.active == step {
        ProgressView().controlSize(.small)
        if step != .updates && step != .monitor {
          Button("Skip") { model.skipSmartStep() }.buttonStyle(.bordered)
        }
      } else if plan.reports[step] != nil || (step == .monitor && plan.blockers != nil) {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.sea)
      }
    } else if step == .updates {
      if updates.busy {
        ProgressView().controlSize(.small)
      } else if updates.checked {
        Button("Review") { model.showSmart(.updates) }.buttonStyle(.bordered)
          .accessibilityLabel("Review app and CLI updates")
      } else {
        Button("Check online") { updates.check() }.buttonStyle(.bordered)
      }
    } else if step == .monitor {
      Button("Open tools") { maintenance = true }.buttonStyle(.bordered)
    } else if let result = plan.reports[step], !result.items.isEmpty {
      Button("Review") { model.showSmart(step) }.buttonStyle(.bordered)
        .accessibilityLabel("Review \(title(step))")
    } else if plan.reports[step] == nil {
      Button("Open tool") { model.go(step == .smart ? .cleanup : step) }.buttonStyle(.bordered)
    }
  }

  private func row(_ step: Page) -> some View {
    HStack(spacing: 14) {
      Image(systemName: step == .smart ? Page.cleanup.symbol : step.symbol)
        .font(.system(size: 16, weight: .medium)).foregroundStyle(Color.sea)
        .frame(width: 36, height: 36).background(
          Color.selected, in: RoundedRectangle(cornerRadius: 10))
      VStack(alignment: .leading, spacing: 4) {
        Text(title(step)).font(.system(size: 14, weight: .semibold))
        Text(note(step)).font(.system(size: 12)).foregroundStyle(
          plan.failures[step] == nil ? Color.muted : Color.caution
        )
        .lineLimit(2).help(note(step))
      }
      Spacer()
      action(step)
    }.padding(.horizontal, 16).frame(minHeight: 65)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Button {
          if plan.detail == nil { model.go(.home) } else { model.showSmart(nil) }
        } label: {
          Image(systemName: "arrow.left").font(.title2)
        }
        .help(plan.detail == nil ? "Back to Overview" : "Back to Smart Scan")
        if plan.detail != .updates {
          Text(plan.detail.map(title) ?? "Smart Scan").heading()
        }
        Spacer()
        if plan.detail != nil {
          if plan.detail != .updates { ExclusionButton() }
          Button("All results") { model.showSmart(nil) }.buttonStyle(.bordered)
        } else if model.scanning {
          Button("Cancel") { model.cancelScan() }.buttonStyle(.bordered).keyboardShortcut(
            .cancelAction)
        } else {
          Button("Rescan") { model.scan() }.buttonStyle(ActionStyle()).keyboardShortcut(
            "r", modifiers: .command)
        }
      }
      if plan.detail == .updates {
        UpdateView()
      } else if let detail = plan.detail, let report = model.report {
        if detail == .malware { ProtectionOptions() }
        Review(report: report)
      } else {
        Text(
          plan.stopped
            ? "Scan stopped. Completed checks are available below."
            : "Review caches, logs and downloads. Duplicate and protection checks cover Downloads."
        )
        .foregroundStyle(Color.muted)
        ScrollView {
          VStack(spacing: 0) {
            ForEach(SmartPlan.local + [.updates]) { step in
              if step != .smart { Divider().padding(.horizontal, 16) }
              row(step)
            }
          }.padding(.vertical, 4).panel().padding(1)
          Toggle("Include online update checks in Smart Scan", isOn: $model.includeUpdateCheck)
            .toggleStyle(.switch).frame(maxWidth: .infinity, alignment: .leading)
            .disabled(updates.busy).padding(.top, 12)
          Text(
            "This session only. Checks contact package registries and publishers. No updates are installed."
          )
          .font(.caption).foregroundStyle(Color.muted).frame(
            maxWidth: .infinity, alignment: .leading)
          if let active = plan.active {
            Text("Checking \(title(active).lowercased()) · One check runs at a time")
              .font(.caption).foregroundStyle(Color.sea).padding(.top, 8)
          }
        }
      }
    }.sheet(isPresented: $maintenance) { SystemCare() }
  }
}
