import Foundation

@MainActor func exclusionTests() {
  let suite = "Test-Exclusions-" + UUID().uuidString
  let defaults = UserDefaults(suiteName: suite)!
  defer { defaults.removePersistentDomain(forName: suite) }

  let paths = CleanupExclusions([
    "/a/b", "/a/b/c", "/a/B", "/a/d", "/café", "/f/ß", "/z/", "relative"
  ])
  precondition(paths.paths.count == 6)
  for path in ["/", "/A", "/a/b", "/a/B/c", "/a/d/g", "/CAFE\u{301}", "/f/SS", "/Z"] {
    precondition(paths.blocks(path))
  }
  for path in ["/a/b2", "/a/c", "/a/da", "/cafe", "/z-old", "/x"] {
    precondition(!paths.blocks(path))
  }
  precondition(CleanupExclusions(["/"]).blocks("/any/path"))

  func row(_ path: String, _ kind: String = "Rust builds", group: String? = nil) -> Item {
    Item(path: path, kind: kind, token: "", identity: "", bytes: 42, modified: 0,
      directory: group == nil, complete: true, group: group)
  }
  func report(_ rows: [Item]) -> Report {
    Report(items: rows, skipped: 0, visited: rows.count, millis: 0, signatures: nil)
  }
  let model = Model(exclusionDefaults: defaults)
  let a = row("/Projects/North/target")
  let b = row("/Projects/North-2/target")
  model.page = .developer
  model.report = report([a, b])
  model.selectVisible()
  precondition(model.selected == [a.id, b.id])
  model.query = "North-2"
  model.exclude(["/projects/north"])
  precondition(model.selected == [b.id])
  model.query = ""
  precondition(model.review.rows.count == 2 && model.review.selectable == [b.id])
  model.toggle(a)
  precondition(model.selected == [b.id])
  let reopened = Model(exclusionDefaults: defaults)
  precondition(reopened.locked(a) && !reopened.locked(b))
  model.exclude([a.path + "/release"])
  model.removeExclusion("/projects/north")
  precondition(model.locked(a))
  // Stale or injected selections must fail the final action guard.
  model.selected = [a.id]
  model.trash { _ in fatalError("Excluded target reached the move step") }
  precondition(!model.working)
  model.resetSelection()
  model.removeExclusion(a.path + "/release")
  precondition(model.review.selectable == [a.id, b.id] && model.selected.isEmpty)
  precondition(!Model(exclusionDefaults: defaults).locked(a))

  model.page = .duplicates
  let first = row("/files/first", "Files", group: "g")
  let second = row("/files/second", "Files", group: "g")
  model.report = report([first, second])
  model.exclude([second.path])
  model.selectCopies()
  precondition(model.selected == [first.id])

  model.resetSelection()
  model.page = .apps
  let app = row("/Applications/Test.app", "Applications")
  let related = row("/Library/Test", "App data")
  model.report = report([app])
  model.toggle(app)
  model.related = [related]
  model.toggle(related)
  precondition(model.selected == [app.id, related.id])
  model.exclude([related.path])
  precondition(model.selected == [app.id] && model.locked(related))
  model.exclude([app.path])
  precondition(model.relatedApp == nil && model.related.isEmpty && model.selected.isEmpty)

  model.page = .cloud
  model.localOnly = true
  let download = row("/Cloud/Report", "Downloaded")
  model.report = report([download])
  model.toggle(download)
  precondition(model.selected == [download.id])
  model.working = true
  model.exclude(["/Cloud"])
  model.working = false
  precondition(!model.locked(download))
  model.exclude(["/Cloud"])
  precondition(model.locked(download) && model.selected.isEmpty)
  print("Cleanup exclusions passed selection, persistence, duplicate and app checks.")
}
