import Foundation

@MainActor func careTests() async throws {
  let sample = Data(
    """
    Snapshot dates for disk /:
    2024-02-29-005959
    2025-01-03-231344
    """.utf8)
  let dates = try LocalSnapshots.parse(sample)
  precondition(dates == ["2025-01-03-231344", "2024-02-29-005959"])
  let empty = try LocalSnapshots.parse(Data("Snapshot dates for disk /:\n".utf8))
  precondition(empty.isEmpty)
  for invalid in [
    "", "Snapshot dates for disk /:\n2025-02-29-120000", "Error:",
    "2024-01-01-999999", "2024-01-01-023059 trailing", "2024-01-01-011101\nunknown",
  ] {
    precondition((try? LocalSnapshots.parse(Data(invalid.utf8))) == nil)
  }
  var calls = [LocalSnapshots.Request]()
  try LocalSnapshots.thin(.one, expected: dates) { call in
    calls.append(call)
    return sample
  }
  precondition(calls == [.list, .thin(.one)])
  precondition(calls[0].arguments == ["listlocalsnapshotdates", "/"])
  precondition(calls[1].arguments == ["thinlocalsnapshots", "/", "1000000000", "1"])
  for stale in [[], ["2020-04-01-050000"]] {
    do {
      try LocalSnapshots.thin(.ten, expected: stale) { call in
        precondition(call == .list)
        return sample
      }
      fatalError("Stale or empty inventory accepted")
    } catch is ToolError {}
  }
  precondition(!AdminPreview.weekly.supported { $0 != "/usr/sbin/periodic" })
  precondition(!AdminPreview.dns.supported { $0 != "/usr/bin/killall" })
  for preview in AdminPreview.allCases {
    precondition(preview.supported { _ in true })
    precondition(!preview.command.contains("\n") && !preview.command.contains("\r"))
  }
  precondition(
    Set(PrivacyBrowser.allCases.map(\.identifier)).count == PrivacyBrowser.allCases.count)
  for app in PrivacyBrowser.allCases {
    for topic in PrivacyBrowser.Topic.allCases {
      precondition(!app.route(topic).isEmpty)
      if app == .safari {
        precondition(app.link(topic) == nil)
      } else {
        let link = app.link(topic)!
        precondition(["about", "edge", "chrome", "brave"].contains(link.scheme))
        precondition(link.query == nil && link.user == nil && link.password == nil)
        precondition(link.host == "settings" || link.absoluteString == "about:preferences#privacy")
      }
    }
  }
  print("Browser settings routes and snapshot review guards passed.")
}
