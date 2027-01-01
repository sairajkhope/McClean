import Foundation

@MainActor func vendorTests() async throws {
  typealias Vendor = ReleasePublisher
  typealias Version = ReleasePublisher.Version

  precondition(Version("v1.9.12")! < Version("1.10")!)
  precondition(Version("1.20")! == Version("1.20.0.0")!)
  precondition(Version("134.0.7031.9")! < Version("134.0.7031.10")!)
  for raw in [
    "", "v", "42", "1..2", "v1.0-rc1", "1.9+12", "2.3.4.5.6", "-1.0", "1.2\n",
    "1.2345678901", "1.2 ", "1.2/3", "１.２",
  ] {
    precondition(Version(raw) == nil)
  }

  let vs = Data(#"["1.90.1","1.89.0"]"#.utf8)
  let ff = Data(#"{"LATEST_FIREFOX_VERSION":"112.0","FIREFOX_ESR":"101.1esr"}"#.utf8)
  let chrome = Data(#"[{"platform":"Mac","channel":"Stable","version":"123.0.2345.10"}]"#.utf8)
  let beta = Data(#"[{"platform":"Mac","channel":"Beta","version":"123.0.2345.10"}]"#.utf8)
  let repo = Data(
    #"{"draft":false,"prerelease":false,"tag_name":"v2.1.0","html_url":"https://example.invalid/"}"#
      .utf8)
  precondition(Vendor.code.release(in: vs) == Version("1.90.1"))
  precondition(Vendor.firefox.release(in: ff) == Version("112.0"))
  precondition(Vendor.chrome.release(in: chrome) == Version("123.0.2345.10"))
  precondition(Vendor.chrome.release(in: beta) == nil)
  for publisher in [Vendor.obsidian, .signal, .keepass] {
    precondition(publisher.release(in: repo) == Version("2.1.0"))
    precondition(publisher.review.host == "github.com")
    for value in [
      #"{"draft":false,"prerelease":true,"tag_name":"v2.1.0"}"#,
      #"{"draft":true,"prerelease":false,"tag_name":"v2.1.0"}"#,
      #"{"draft":false,"prerelease":false,"tag_name":"file:///other.app"}"#,
      #"{"tag_name":"v1.2.3"}"#,
    ] {
      precondition(publisher.release(in: Data(value.utf8)) == nil)
    }
  }
  for publisher in Vendor.allCases {
    precondition(publisher.feed.scheme == "https" && publisher.review.scheme == "https")
    precondition(publisher.release(in: Data(repeating: 0, count: Vendor.byteLimit + 1)) == nil)
    precondition(publisher.release(in: Data("[]".utf8)) == nil)
  }
  func plist(_ publisher: Vendor, version: String = "1.6.0") throws -> Data {
    try PropertyListSerialization.data(
      fromPropertyList: [
        "CFBundleIdentifier": publisher.bundleID,
        "CFBundleShortVersionString": version,
        "SUFeedURL": "https://example.invalid/",
      ], format: .binary, options: 0)
  }
  let good = try plist(.code)
  let wrong = try plist(.keepass)
  let nonstable = try plist(.chrome, version: "1.2-preview")
  let signal = try plist(.signal)
  let firefox = try plist(.firefox)
  let inventory = Vendor.inventory(in: [URL(fileURLWithPath: "/A"), URL(fileURLWithPath: "/B")]) {
    url in
    switch url.lastPathComponent {
    case "Firefox.app": return firefox
    case "Visual Studio Code.app": return good
    case "Google Chrome.app": return nonstable
    case "Obsidian.app": return wrong
    case "Signal.app": return signal
    default: return nil
    }
  }
  precondition(inventory.count == 6 && Set(inventory.map(\.id)).count == 6)

  actor Stub {
    var calls = [Vendor]()
    func load(_ app: Vendor, response: Data) throws -> Data {
      calls.append(app)
      guard app == .code else { throw URLError(.timedOut) }
      return response
    }
  }
  let stub = Stub()
  var results = [Vendor: Vendor.Result]()
  await Vendor.check(
    installed: inventory, selection: [.firefox, .code, .chrome],
    fetch: { try await stub.load($0, response: vs) },
    didCheck: { app, result in results[app] = result }
  )
  let calls = await stub.calls
  precondition(calls == [.firefox, .code])
  precondition(results[.firefox] == .unavailable && results[.code] == .latest(Version("1.90.1")!))

  await Vendor.check(
    installed: inventory, selection: [], fetch: { _ in fatalError("Unselected feed") },
    didCheck: { _, _ in fatalError("Unexpected response") }
  )
  let task = Task {
    await Vendor.check(
      installed: inventory, selection: [.signal, .code],
      fetch: { _ in
        try await Task.sleep(for: .seconds(1))
        return vs
      },
      didCheck: { _, _ in fatalError("Canceled request published results") }
    )
  }
  task.cancel()
  await task.value
  print("Publisher checks passed with local fixtures, explicit selection and cancellation.")
}
