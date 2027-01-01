import SwiftUI

struct AuditEntry: Identifiable, Sendable {
  let id = UUID()
  let name, detail: String
  let path: URL?
}

enum Audit {
  static func children(_ root: URL) -> [URL] {
    guard !Task.isCancelled, root.path == root.resolvingSymlinksInPath().path else { return [] }
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    return entries.filter {
      (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }
  }
  static func read(_ url: URL) -> Data? {
    guard !Task.isCancelled, url.path == url.resolvingSymlinksInPath().path,
      let props = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
      props.isRegularFile == true, (props.fileSize ?? 0) < 4_000_000
    else { return nil }
    return try? Data(contentsOf: url)
  }
  static func plist(_ url: URL) -> [String: Any]? {
    guard let data = read(url) else { return nil }
    return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
  }
  static func permissions(_ info: [String: Any]) -> [String] {
    info.keys.compactMap { key in
      guard key.hasPrefix("NS"), key.hasSuffix("UsageDescription"), key.count > 18 else {
        return nil
      }
      return String(key.dropFirst(2).dropLast("UsageDescription".count))
    }.sorted()
  }
  static func declarations() -> [AuditEntry] {
    ["/Applications", home.path + "/Applications", "/System/Applications"].flatMap { root in
      children(URL(fileURLWithPath: root)).compactMap { app -> AuditEntry? in
        guard app.pathExtension == "app",
          let info = plist(app.appendingPathComponent("Contents/Info.plist"))
        else { return nil }
        let requests = permissions(info)
        if requests.isEmpty { return nil }
        return AuditEntry(
          name: app.deletingPathExtension().lastPathComponent,
          detail: requests.joined(separator: " · "), path: app)
      }
    }
  }
  static func grants() throws -> [AuditEntry] {
    struct Decision: Decodable {
      let service, client: String
      let authValue: Int
      enum CodingKeys: String, CodingKey {
        case service
        case client
        case authValue = "auth_value"
      }
    }
    let db = home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
    let data = try Tool.run(
      "/usr/bin/sqlite3",
      ["-readonly", "-json", db.path, "SELECT client, service, auth_value FROM access LIMIT 5000"])
    if data.isEmpty { return [] }
    return try JSONDecoder().decode([Decision].self, from: data).map { row in
      let status = [0: "Denied", 2: "Allowed", 3: "Limited"][row.authValue] ?? "Unknown"
      return AuditEntry(
        name: row.client,
        detail: row.service.replacingOccurrences(of: "kTCCService", with: "") + " · " + status,
        path: nil)
    }
  }
  static func jobs() -> [AuditEntry] {
    [
      Background.agentDir, URL(fileURLWithPath: "/Library/LaunchAgents"),
      URL(fileURLWithPath: "/Library/LaunchDaemons"),
    ].flatMap { root in
      children(root).compactMap { file -> AuditEntry? in
        guard file.pathExtension == "plist" else { return nil }
        let info = plist(file)
        let name = info?["Label"] as? String ?? file.lastPathComponent
        let executable =
          info?["Program"] as? String ?? (info?["ProgramArguments"] as? [String])?.first
          ?? "Unknown command"
        return AuditEntry(
          name: name, detail: root.lastPathComponent + " · " + shortPath(executable), path: file)
      }
    }
  }
  static func json(_ url: URL) -> [String: Any]? {
    guard let data = read(url) else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
  static func extensions() -> [AuditEntry] {
    let base = home.appendingPathComponent("Library/Application Support")
    var result = [AuditEntry]()
    for (browser, folder) in [
      ("Chrome", "Google/Chrome"), ("Edge", "Microsoft Edge"),
      ("Brave", "BraveSoftware/Brave-Browser"), ("Chromium", "Chromium"), ("Arc", "Arc/User Data"),
    ] {
      for profile in children(base.appendingPathComponent(folder))
      where profile.lastPathComponent == "Default"
        || profile.lastPathComponent.hasPrefix("Profile ")
      {
        for ext in children(profile.appendingPathComponent("Extensions")) {
          guard
            let version = children(ext).max(by: {
              $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                == .orderedAscending
            }),
            let manifest = json(version.appendingPathComponent("manifest.json"))
          else { continue }
          var name = manifest["name"] as? String ?? ext.lastPathComponent
          if name.hasPrefix("__MSG_") {
            let key = String(name.dropFirst(6).dropLast(2))
            let translations = json(version.appendingPathComponent("_locales/en/messages.json"))
            name =
              (translations?[key] as? [String: Any])?["message"] as? String ?? ext.lastPathComponent
          }
          let permissions = ["permissions", "host_permissions"].flatMap {
            manifest[$0] as? [String] ?? []
          }
          let summary = ([browser, profile.lastPathComponent] + permissions).joined(
            separator: " · ")
          result.append(AuditEntry(name: name, detail: summary, path: version))
        }
      }
    }
    for profile in children(base.appendingPathComponent("Firefox/Profiles")) {
      let addons =
        json(profile.appendingPathComponent("extensions.json"))?["addons"] as? [[String: Any]] ?? []
      for addon in addons where addon["type"] as? String == "extension" {
        let name =
          (addon["defaultLocale"] as? [String: Any])?["name"] as? String ?? addon["id"] as? String
          ?? "Extension"
        let enabled = addon["active"] as? Bool == true
        result.append(
          AuditEntry(
            name: name,
            detail: "Firefox · " + profile.lastPathComponent
              + (enabled ? " · Active" : " · Inactive"), path: profile))
      }
    }
    for type in ["com.apple.Safari.web-extension", "com.apple.Safari.extension"] {
      guard !Task.isCancelled,
        let data = try? Tool.run("/usr/bin/pluginkit", ["-m", "-p", type], timeout: 10)
      else { continue }
      for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
        result.append(
          AuditEntry(
            name: String(line).trimmingCharacters(in: .whitespaces),
            detail: "Safari · Registered extension", path: nil))
      }
    }
    return result
  }
}

struct PrivacyView: View {
  @State private var showBrowserCleanup = false
  @State private var tab = 0
  @State private var cache = [Int: [AuditEntry]]()
  @State private var entries = [AuditEntry]()
  @State private var query = ""
  @State private var loading = false
  @State private var error = ""
  @State private var refresh = UUID()
  let titles = ["App requests", "Decisions", "Background jobs", "Extensions"]
  let notes = [
    "Privacy categories declared by apps. A declaration doesn’t mean access is granted.",
    "Recorded decisions in the current user’s privacy database, where readable. Check System Settings for effective access.",
    "Local agents and daemons registered on disk. Jobs may be inactive.",
    "Installed Chrome, Edge, Brave, Chromium, Arc, Firefox and Safari extensions in accessible profiles. Some may be disabled.",
  ]
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Text("Privacy Dashboard").heading()
        Spacer()
        Button("Browser Data…") { showBrowserCleanup = true }
          .buttonStyle(.bordered)
          .sheet(isPresented: $showBrowserCleanup) { BrowserCleanup() }
        Button("System Settings…") {
          NSWorkspace.shared.open(
            URL(
              string: tab == 2
                ? "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
                : "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
        }.buttonStyle(.bordered)
        Button("Refresh") {
          cache[tab] = nil
          refresh = UUID()
        }.buttonStyle(ActionStyle()).disabled(loading)
      }
      Picker("Audit", selection: $tab) {
        ForEach(titles.indices, id: \.self) { i in Text(titles[i]).tag(i) }
      }.labelsHidden().pickerStyle(.segmented)
      Text(notes[tab]).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      let rows =
        query.isEmpty
        ? entries
        : entries.filter {
          $0.name.localizedCaseInsensitiveContains(query)
            || $0.detail.localizedCaseInsensitiveContains(query)
        }
      HStack {
        Text("\(rows.count) entries").fontWeight(.semibold)
        Spacer()
        SearchBox(prompt: "Search", query: $query).frame(width: 220)
      }
      if rows.isEmpty {
        WorkflowState(
          symbol: "hand.raised",
          title: loading
            ? "Checking…"
            : !error.isEmpty
              ? "Access unavailable" : query.isEmpty ? "No accessible entries" : "No matches",
          detail: !error.isEmpty
            ? error : query.isEmpty || loading ? "" : "Clear the search to see all entries.",
          loading: loading
        ).panel()
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(rows) { row in
              HStack(spacing: 12) {
                Image(systemName: ["app", "hand.raised", "bolt", "puzzlepiece.extension"][tab])
                  .font(
                    .title3
                  ).foregroundStyle(Color.sea)
                VStack(alignment: .leading, spacing: 5) {
                  Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                  Text(row.detail).foregroundStyle(Color.muted).lineLimit(2).font(.callout)
                    .textSelection(.enabled)
                }
                Spacer()
                if let path = row.path {
                  RevealButton(url: path)
                }
              }.padding(14).help(row.detail)
              Divider()
            }
          }
        }.listSurface()
      }
    }.onChange(of: tab) { _, _ in
      query = ""
      refresh = UUID()
    }.task(id: refresh) {
      let index = tab
      error = ""
      if let cached = cache[index] {
        entries = cached
        loading = false
        return
      }
      loading = true
      entries = []
      do {
        let job = Task.detached(priority: .utility) { () throws -> [AuditEntry] in
          let list: [AuditEntry]
          switch index {
          case 0: list = Audit.declarations()
          case 1: list = try Audit.grants()
          case 2: list = Audit.jobs()
          default: list = Audit.extensions()
          }
          try Task.checkCancellation()
          return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        let result = try await withTaskCancellationHandler(
          operation: { try await job.value }, onCancel: { job.cancel() })
        if !Task.isCancelled {
          cache[index] = result
          entries = result
        }
      } catch {
        if !Task.isCancelled {
          self.error =
            "macOS privacy decisions are unavailable. Review access in System Settings → Privacy & Security."
        }
      }
      if !Task.isCancelled { loading = false }
    }
  }
}

// The browser applies any changes to its own active profile. Internal URLs
// remain visible for versions that reject an external settings request.
enum PrivacyBrowser: String, CaseIterable, Sendable {
  case safari = "Safari"
  case chrome = "Chrome"
  case edge = "Edge"
  case firefox = "Firefox"
  case brave = "Brave"
  case chromium = "Chromium"

  enum Topic: String, CaseIterable {
    case history = "History"
    case cookies = "Site data"
    case forms = "AutoFill"
    case sessions = "Sessions"
  }

  var identifier: String {
    switch self {
    case .safari: "com.apple.Safari"
    case .chrome: "com.google.Chrome"
    case .edge: "com.microsoft.edgemac"
    case .firefox: "org.mozilla.firefox"
    case .brave: "com.brave.Browser"
    case .chromium: "org.chromium.Chromium"
    }
  }

  private var profiles: String? {
    switch self {
    case .safari: nil
    case .chrome: "Google/Chrome"
    case .edge: "Microsoft Edge"
    case .firefox: "Firefox/Profiles"
    case .brave: "BraveSoftware/Brave-Browser"
    case .chromium: "Chromium"
    }
  }

  func link(_ topic: Topic) -> URL? {
    if self == .safari { return nil }
    if self == .firefox { return URL(string: "about:preferences#privacy") }
    let scheme = self == .edge ? "edge" : self == .brave ? "brave" : "chrome"
    return URL(string: "\(scheme)://settings/clearBrowserData")
  }

  func route(_ topic: Topic) -> String {
    if self == .safari {
      switch topic {
      case .history: return "History → Clear History. Choose a time range."
      case .cookies:
        return "Safari → Settings → Privacy → Manage Website Data. Select sites to remove."
      case .forms:
        return "Safari → Settings → AutoFill. Use Edit beside the type you want to review."
      case .sessions:
        return
          "Save open tabs, then close them. Sign out of sites or remove selected sites in Settings → Privacy → Manage Website Data."
      }
    }
    if self == .firefox {
      switch topic {
      case .history:
        return "History → Clear Recent History. Review the time range and browsing history."
      case .cookies:
        return
          "Settings → Privacy & Security → Cookies and Site Data. Manage the sites you want to remove."
      case .forms:
        return
          "History → Clear Recent History. Review form and search history. Manage saved addresses in Settings → Privacy & Security."
      case .sessions:
        return
          "Save and close tabs. Review active logins in Clear Recent History and cookies in Settings → Privacy & Security."
      }
    }
    let path =
      self == .edge
      ? "Settings → Privacy, search, and services → Clear browsing data."
      : "Settings → Privacy and security → Delete browsing data."
    switch topic {
    case .history: return path + " Review browsing history and the time range."
    case .cookies: return path + " Review cookies and other site data."
    case .forms:
      return path
        + " Look for autofill form data under advanced options. Saved passwords are separate."
    case .sessions:
      return path
        + " Save and close tabs. Review cookies to end site sessions. Check startup settings for session restore."
    }
  }

  // Count only regular files or local directories at known locations.
  // Do not open these databases or enumerate the contents of session folders.
  func inventory(at support: URL) throws -> (profiles: Int, stores: [Topic: Int]) {
    guard let profiles else { throw ToolError("Review Safari data in Safari.") }
    let root = support.appendingPathComponent(profiles, isDirectory: true)
    guard Background.physicalPath(root) == root.path, local(root, folder: true),
      let entries = FileManager.default.enumerator(
        at: root,
        includingPropertiesForKeys: nil,
        options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])
    else { throw ToolError("Profile locations are unavailable.") }
    let known: [Topic: [String]] =
      self == .firefox
      ? [
        .history: ["places.sqlite"], .cookies: ["cookies.sqlite"],
        .forms: ["formhistory.sqlite", "autofill-profiles.json"],
        .sessions: ["sessionstore.jsonlz4", "sessionstore-backups"],
      ]
      : [
        .history: ["History"], .cookies: ["Network/Cookies", "Cookies"], .forms: ["Web Data"],
        .sessions: ["Sessions"],
      ]
    func local(_ url: URL, folder: Bool = false) -> Bool {
      var info = stat()
      guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else {
        return false
      }
      let type = info.st_mode & S_IFMT
      return type == S_IFDIR || (!folder && type == S_IFREG)
    }
    var count = 0
    var stores = [Topic: Int]()
    for case let profile as URL in entries.prefix(512) {
      try Task.checkCancellation()
      guard
        self == .firefox || profile.lastPathComponent == "Default"
          || profile.lastPathComponent.hasPrefix("Profile "), local(profile, folder: true)
      else { continue }
      count += 1
      for (category, paths) in known {
        if paths.contains(where: { name in
          if name.contains("/")
            && !local(profile.appendingPathComponent("Network", isDirectory: true), folder: true)
          {
            return false
          }
          return local(profile.appendingPathComponent(name, isDirectory: false))
        }) {
          stores[category, default: 0] += 1
        }
      }
    }
    guard count > 0 else { throw ToolError("No readable standard profile folders found.") }
    return (count, stores)
  }
}

private struct BrowserCleanup: View {
  @Environment(\.dismiss) private var dismiss
  @State private var browser = PrivacyBrowser.safari
  @State private var topic = PrivacyBrowser.Topic.history
  @State private var apps = [PrivacyBrowser: URL]()
  @State private var audit: (profiles: Int, stores: [PrivacyBrowser.Topic: Int])?
  @State private var checking = false
  @State private var status = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Browser data").sectionTitle()
        Spacer()
        Picker("Browser", selection: $browser) {
          ForEach(PrivacyBrowser.allCases, id: \.self) { item in
            Text(item.rawValue).tag(item)
          }
        }.labelsHidden().frame(width: 155).disabled(checking)
      }
      Picker("Data", selection: $topic) {
        ForEach(PrivacyBrowser.Topic.allCases, id: \.self) { item in
          Text(item.rawValue).tag(item)
        }
      }.labelsHidden().pickerStyle(.segmented)
      VStack(alignment: .leading, spacing: 11) {
        Text("Review in \(browser.rawValue)").fontWeight(.semibold)
        Text(browser.route(topic)).fixedSize(horizontal: false, vertical: true)
        if let link = browser.link(topic) {
          HStack {
            Text(link.absoluteString).font(.system(size: 12, design: .monospaced))
              .textSelection(.enabled)
            Spacer(minLength: 0)
            Button("Copy link") {
              let board = NSPasteboard.general
              board.clearContents()
              status =
                board.setString(link.absoluteString, forType: .string)
                ? "Paste the link in the browser’s address bar." : "Couldn’t copy the link."
            }.buttonStyle(.bordered)
          }
        }
        Divider()
        if browser != .safari {
          HStack {
            if let audit {
              Text(
                "\(audit.stores[topic] ?? 0) of \(audit.profiles) profiles show a matching store.")
            } else {
              Text("Check file presence only. No browsing records are read.")
            }
            Spacer()
            Button(checking ? "Checking…" : audit == nil ? "Check profiles" : "Check again") {
              inspect()
            }.buttonStyle(.bordered).disabled(checking)
          }.font(.callout).foregroundStyle(Color.muted)
        } else {
          Text("Use Safari’s built-in controls to manage its protected website data.")
            .font(.callout).foregroundStyle(Color.muted)
        }
      }.padding(16).panel()
      Text(
        "Check the active profile and the browser’s selected categories before confirming. Clearing site data can sign you out. Synced changes may affect other devices."
      )
      .foregroundStyle(Color.caution).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Text(apps[browser] == nil ? "\(browser.rawValue) wasn’t found on this Mac." : status)
        .font(.callout).foregroundStyle(Color.muted).lineLimit(2)
      HStack {
        Button("Close") { dismiss() }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
        Spacer()
        Button("Open \(browser.rawValue) ↗") { open() }.buttonStyle(ActionStyle())
          .disabled(apps[browser] == nil)
      }
    }.padding(24).frame(width: 550, height: 464).sheetSurface()
      .onAppear {
        for item in PrivacyBrowser.allCases {
          apps[item] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.identifier)
        }
      }
      .onChange(of: browser) {
        audit = nil
        status = ""
      }
      .onChange(of: topic) { status = "" }
  }

  private func inspect() {
    let selected = browser
    checking = true
    status = ""
    Task {
      defer { checking = false }
      do {
        audit = try await Task.detached(priority: .utility) {
          try selected.inventory(at: home.appendingPathComponent("Library/Application Support"))
        }.value
        status = "A store can be empty or shared by several categories."
      } catch {
        audit = nil
        status = error.localizedDescription
      }
    }
  }

  private func open() {
    guard let app = apps[browser] else { return }
    let target = browser
    let selected = topic
    Task {
      let config = NSWorkspace.OpenConfiguration()
      let link = target.link(selected)
      do {
        if let link {
          _ = try await NSWorkspace.shared.open(
            [link], withApplicationAt: app, configuration: config)
        } else {
          _ = try await NSWorkspace.shared.openApplication(at: app, configuration: config)
        }
        guard target == browser && selected == topic else { return }
        status =
          link == nil
          ? "Complete your review in Safari."
          : "If settings didn’t open, copy the link into the browser’s address bar."
      } catch {
        guard target == browser && selected == topic else { return }
        if link != nil,
          (try? await NSWorkspace.shared.openApplication(at: app, configuration: config)) != nil
        {
          status = "Copy the link into the browser’s address bar to open settings."
        } else {
          status = "Open \(target.rawValue) from Applications and follow the steps above."
        }
      }
    }
  }
}
