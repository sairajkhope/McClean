import Foundation

@MainActor func automaticTests() async throws {
  precondition(Updates.trustedExecutable("/usr/bin/codesign", prefix: "/usr"))
  precondition(!Updates.trustedExecutable("/usr/bin/codesign", prefix: "/usr/local"))
  precondition(!Updates.trustedExecutable("/usr/bin", prefix: "/usr"))
  let invocation = UpdateInvocation.init
  precondition(invocation([]) == .scheduled)
  precondition(invocation(["--preview"]) == .preview)
  precondition(invocation(["--preview", "--standalone-json"]) == .standaloneJSON)
  precondition(invocation(["--standalone-json"]) == .standaloneJSON)
  precondition(invocation(["--snapshot", "/example"]) == .snapshot("/example"))
  for bad in [
    ["--install"], ["--prevew"], ["--snapshot"], ["--snapshot", "--preview"],
    ["--preview", "--unknown"], ["--standalone-json", "--install"],
  ] {
    precondition(invocation(bad) == nil)
  }
  let helper = "/App/Contents/MacOS/daily-updates"
  var plist =
    try PropertyListSerialization.propertyList(from: DailyJob.configuration(helper), format: nil)
    as! [String: Any]
  precondition(DailyJob.matches(plist, executable: helper))
  precondition(!DailyJob.matches(plist, executable: "/other"))
  plist["ProgramArguments"] = [helper, "--flag"]
  precondition(!DailyJob.matches(plist, executable: helper))
  let app = Change(
    source: .sparkle, name: "Demo", current: "1.0", latest: "Signed update",
    path: "/Users/private/Applications/Demo.app")
  let preview = try Maintenance.StandaloneReport(checked: 2, failed: 1, changes: [app]).json()
  let json = try JSONSerialization.jsonObject(with: preview) as! [String: Any]
  precondition(!String(decoding: preview, as: UTF8.self).contains("private"))
  precondition(json["checked"] as? Int == 2 && json["failed"] as? Int == 1)
  precondition(
    json["items"] as? [[String: String]] == [
      ["name": "Demo", "current": "1.0", "latest": "Signed update"]
    ])

  let change = Change(source: .npm, name: "@demo/tool", current: "1.2.3", latest: "1.2.5")
  let legacy = Data(#"{"install":["npm","Formulae"],"refreshBrew":false,"excluded":[]}"#.utf8)
  var policy = try JSONDecoder().decode(UpdatePolicy.self, from: legacy)
  precondition(!policy.allows(change) && policy.activeSources == [.formula])
  policy.setAutomatic(.npm, enabled: true)
  let saved = try JSONDecoder().decode(UpdatePolicy.self, from: JSONEncoder().encode(policy))
  precondition(saved.allows(change))
  policy.excluded.insert(change.id)
  precondition(!policy.allows(change))
  policy.excluded = []
  policy.setAutomatic(.npm, enabled: false)
  precondition(!policy.allows(change) && policy.activeSources == [.formula])
  for bad in ["1.2.3", "1.2.2", "1.3.0", "2.0.0", "1.2.4-beta", "1.2.004", "1.2.4\n", "1.2.4+dev"] {
    precondition(
      !saved.allows(Change(source: .npm, name: change.name, current: "1.2.3", latest: bad)))
  }
  for name in [
    "node", "npm", "corepack", "-g", "a/b", "@scope/tool/other", "tool@1.2.3", "a\n", "a..b",
  ] {
    precondition(Maintenance.npmSpec(name, "1.2.4") == nil)
  }

  let fm = FileManager.default
  let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let item = tmp.appendingPathComponent("node_modules/" + change.name)
  try fm.createDirectory(at: item, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: tmp) }
  let location = Background.physicalPath(item)!
  var calls = [[String]]()
  var installed = change.current
  var linked = false
  var malicious = false
  var usesRepository = false
  var hasHooks = false
  var registry = "https://registry.npmjs.org/"
  let repository = ["url": "git+https://example.invalid/demo/tool.git"]
  func npm(_ tool: String, _ args: [String]) throws -> Data {
    precondition(tool == "/fixture/npm" && args.contains("--ignore-scripts"))
    calls.append(args)
    switch args.first {
    case "config": return Data(registry.utf8)
    case "ls":
      var entry: [String: Any] = [
        "version": installed, "name": change.name, "path": location,
        "link": linked, "resolved": Maintenance.registryTarball(change.name, version: installed),
      ]
      if usesRepository {
        entry["resolved"] = nil
        entry["repository"] = repository
      }
      return try JSONSerialization.data(withJSONObject: ["dependencies": [change.name: entry]])
    case "view":
      let tarball =
        malicious
        ? "http://other.invalid/tool.tgz"
        : Maintenance.registryTarball(change.name, version: change.latest)
      let digest = Data(repeating: 42, count: 64).base64EncodedString()
      return try JSONSerialization.data(
        withJSONObject: [
          "name": change.name, "version": change.latest,
          "repository": repository, "scripts": hasHooks ? ["install": "example"] : [:],
          "dist": ["tarball": tarball, "integrity": "sha512-" + digest],
        ] as [String: Any])
    case "install":
      precondition(args.suffix(2) == ["--", "@demo/tool@1.2.5"] && args.contains("--global"))
      installed = change.latest
      return Data()
    default: fatalError("Unexpected npm action")
    }
  }
  func testNPM(authorized: Bool = true) throws {
    try Maintenance.installNPM(change, automatic: true, executable: "/fixture/npm", run: npm) {
      if !authorized { throw Maintenance.review }
    }
  }
  try testNPM()
  precondition(calls.map { $0.first! } == ["config", "config", "view", "ls", "install", "ls"])
  calls = []
  do {
    try testNPM()
    fatalError("Installed stale update")
  } catch is ToolError {}
  installed = change.current
  linked = true
  do {
    try testNPM()
    fatalError("Upgraded linked package")
  } catch is ToolError {}
  linked = false
  malicious = true
  do {
    try testNPM()
    fatalError("Accepted alternate source")
  } catch is ToolError {}
  malicious = false
  do {
    try testNPM(authorized: false)
    fatalError("Ignored revoked approval")
  } catch is ToolError {}
  hasHooks = true
  do {
    try testNPM()
    fatalError("Automatic upgrade requires lifecycle hooks")
  } catch is ToolError {}
  hasHooks = false
  registry = "https://private.invalid/"
  do {
    try testNPM()
    fatalError("Accepted private registry")
  } catch is ToolError {}
  precondition(!calls.contains { $0.first == "install" })
  registry = "https://registry.npmjs.org/"
  usesRepository = true
  try testNPM()
  precondition(installed == change.latest)

  calls = []
  func manualNPM() throws {
    try Maintenance.installNPM(
      change, automatic: false, executable: "/fixture/npm", run: npm, authorize: {})
  }
  installed = "2.5.0"
  do {
    try manualNPM()
    fatalError("Downgraded changed npm tool")
  } catch is ToolError {}
  installed = change.current
  linked = true
  do {
    try manualNPM()
    fatalError("Replaced linked npm tool")
  } catch is ToolError {}
  precondition(!calls.contains { $0.first == "install" })
  linked = false
  try manualNPM()
  precondition(installed == change.latest)
  for status: Int32 in [1, 2] {
    for args in [
      ["outdated", "--json=v2", "--formula", "demo"], ["upgrade", "--formula", "demo"],
    ] {
      do {
        _ = try Maintenance.packageResponse(args, status: status, data: Data("{}".utf8))
        fatalError("Accepted an invalid Homebrew result")
      } catch is ToolError {}
    }
  }

  let formula = Change(source: .formula, name: "demo", current: "1", latest: "2")
  var version = "1"
  var pinned = false
  var tap = "homebrew/core"
  func brew(_ path: String, _ args: [String]) throws -> Data {
    precondition(path == "/fixture/brew" && args.last == "demo")
    calls.append(args)
    switch args.first {
    case "info":
      return try Maintenance.packageResponse(
        args, status: 0,
        data: Data(
          #"{"formulae":[{"tap":"\#(tap)","name":"demo","installed":[{"version":"\#(version)"}],"pinned":false}]}"#
            .utf8))
    case "outdated":
      return try Maintenance.packageResponse(
        args, status: 1,
        data: Data(
          #"{"formulae":[{"name":"demo","installed_versions":["1"],"current_version":"2","pinned":\#(pinned)}],"casks":[]}"#
            .utf8))
    case "upgrade":
      precondition(args == ["upgrade", "--formula", "demo"])
      version = "2"
      return Data()
    default: fatalError("Unexpected brew action")
    }
  }
  func testBrew() throws {
    try Maintenance.installBrew(
      formula, automatic: true, executable: "/fixture/brew", run: brew,
      protect: { paths, action in
        precondition(paths.isEmpty)
        try action()
      }, authorize: {})
  }
  calls = []
  try testBrew()
  precondition(calls.map { $0.first! } == ["info", "outdated", "upgrade", "info"])
  calls = []
  do {
    try testBrew()
    fatalError("Upgraded a changed version")
  } catch is ToolError {}
  version = "1"
  pinned = true
  do {
    try testBrew()
    fatalError("Ignored pin")
  } catch is ToolError {}
  pinned = false
  tap = "other/tap"
  do {
    try testBrew()
    fatalError("Allowed third-party tap")
  } catch is ToolError {}
  precondition(!calls.contains { $0.first == "upgrade" })

  let cask = Change(source: .cask, name: "demo", current: "1", latest: "2")
  version = "1"
  var protected = false
  try Maintenance.installBrew(
    cask, automatic: true, executable: "/fixture/brew",
    run: { _, args in
      switch args.first {
      case "info":
        return try Maintenance.packageResponse(
          args, status: 0,
          data: Data(
            #"{"casks":[{"tap":"homebrew/cask","token":"demo","installed":"\#(version)","version":"2","sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","artifacts":[{"app":["Demo.app"]}]}]}"#
              .utf8))
      case "outdated":
        return try Maintenance.packageResponse(
          args, status: 1,
          data: Data(
            #"{"casks":[{"name":"demo","installed_versions":["1"],"current_version":"2","pinned":false}]}"#
              .utf8))
      case "upgrade":
        precondition(protected && args == ["upgrade", "--cask", "demo"])
        version = "2"
        return Data()
      default: fatalError("Unexpected cask action")
      }
    },
    protect: { paths, action in
      precondition(paths == ["/Applications/Demo.app"])
      protected = true
      defer { protected = false }
      try action()
    }, authorize: {})
  precondition(!protected && version == "2")

  var records = [String]()
  var active = saved
  var report = DailyReport { records.append(String(decoding: $0, as: UTF8.self)) }
  try report.process(
    [formula, formula, change, app], note: "Fixture", initial: saved,
    current: { active },
    apply: { item, authorize in
      precondition(item != app)
      if item == change { active.excluded.insert(item.id) }
      do {
        try authorize()
        return item.name + " completed"
      } catch { return item.name + " paused" }
    })
  precondition(records.count == 5 && records.first!.contains("interrupted"))
  precondition(
    records.last!.contains("demo completed") && records.last!.contains("@demo/tool paused"))
  precondition(!records.last!.contains("interrupted"))
  var denied = DailyReport { _ in throw Maintenance.review }
  do {
    try denied.process(
      [formula], note: "", initial: saved, current: { saved },
      apply: { _, _ in
        fatalError("Ran before checkpoint succeeded")
      })
    fatalError("Write failed silently")
  } catch is ToolError {}
  print("Automatic update checks passed using simulated package managers and schedule state.")
}
