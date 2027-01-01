import Foundation

@MainActor func smartTests() async throws {
  let name = "Smart-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defer { defaults.removePersistentDomain(forName: name) }
  let model = Model(exclusionDefaults: defaults)
  model.page = .smart
  let installer = Item(
    path: "/Demo/installer.dmg", kind: "Installers", token: "", identity: "",
    bytes: 200, modified: 0, directory: false, complete: true, group: nil)
  let copies = [installer.path, "/Demo/second"].map {
    Item(
      path: $0, kind: "Duplicates", token: "", identity: "", bytes: 200, modified: 0,
      directory: false, complete: true, group: "test")
  }
  let failed = ScanError("Unavailable")
  func waitForRun() async throws {
    for _ in 0..<200 where model.scanning { try await Task.sleep(for: .milliseconds(10)) }
    precondition(!model.scanning && model.smartTask == nil)
  }
  model.startSmart(
    load: { _, args, progress in
      progress(10000)
      if args.first == "malware" { throw failed }
      return Report(
        items: args.first == "smart" ? [installer] : copies, skipped: 1, visited: 2,
        millis: 12, signatures: nil)
    }, power: { 2 })
  try await waitForRun()
  precondition(model.smart.reports.count == 2 && model.smart.failures[.malware] != nil)
  precondition(model.smart.cleanupBytes == 200 && model.smart.duplicateGroups == 1)
  precondition(model.smart.blockers == 2 && !model.includeUpdateCheck && model.selected.isEmpty)
  model.showSmart(.updates)
  precondition(model.page == .smart && model.report == nil && model.smart.detail == .updates)
  model.showSmart(nil)
  precondition(model.smart.reports.count == 2 && model.smart.detail == nil)
  let updates = UpdateModel()
  updates.check(load: { preconditionFailure("Canceled check contacted the provider") })
  updates.cancelCheck()
  for _ in 0..<100 where updates.busy { try await Task.sleep(for: .milliseconds(1)) }
  precondition(!updates.busy && !updates.checked && !updates.checking)
  model.showSmart(.duplicates)
  model.query = "second"
  precondition(model.review.rows.count == 2 && model.review.selectable.isEmpty)
  model.selectCopies()
  precondition(model.chosen.count == 1)
  model.showSmart(nil)
  precondition(model.chosen.isEmpty && model.report == nil && model.query.isEmpty)
  model.showSmart(.smart)
  model.toggle(installer)
  model.finishCleanup([installer], failures: [], local: false, cloud: false)
  precondition(model.smart.cleanupBytes == 0 && model.smart.duplicateGroups == 0)
  model.showSmart(.duplicates)
  precondition(model.review.rows.isEmpty)
  model.showSmart(nil)
  model.startSmart(
    load: { _, args, _ in
      if args.first == "smart" { Thread.sleep(forTimeInterval: 0.1) }
      return Report(items: [], skipped: 0, visited: 2, millis: 1, signatures: nil)
    }, power: { 0 })
  for _ in 0..<100 where model.smart.active == nil { try await Task.sleep(for: .milliseconds(1)) }
  model.skipSmartStep()
  try await waitForRun()
  precondition(model.smart.skipped == [.smart] && model.smart.reports[.smart] == nil)
  precondition(model.smart.reports[.malware] != nil && model.smart.reports[.duplicates] != nil)
  model.startSmart(
    load: { _, _, _ in
      Thread.sleep(forTimeInterval: 0.03)
      throw failed
    }, power: { 0 })
  await Task.yield()
  model.cancelScan()
  try await Task.sleep(for: .milliseconds(75))
  precondition(model.smart.stopped && model.smart.failures.isEmpty && !model.scanning)
  model.go(.home)
  precondition(model.smart.reports.isEmpty && !model.smart.stopped)
  print("Smart Scan checks passed. Partial results, review, overlap, skip and cancellation.")
}
