import SwiftUI

struct AuditEntry: Identifiable, Sendable {
  let id = UUID()
  let name, detail: String
  let path: URL?
}

enum Audit {
  static func children(_ root: URL) -> [URL] {
    guard root.path == root.resolvingSymlinksInPath().path else { return [] }
    let entries =
      (try? FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    return entries.filter {
      (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false
    }
  }
  static func read(_ url: URL) -> Data? {
    guard url.path == url.resolvingSymlinksInPath().path,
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
      let auth_value: Int
    }
    let db = home.appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
    let data = try Tool.run(
      "/usr/bin/sqlite3",
      ["-readonly", "-json", db.path, "SELECT client, service, auth_value FROM access LIMIT 5000"])
    if data.isEmpty { return [] }
    return try JSONDecoder().decode([Decision].self, from: data).map { row in
      let status = [0: "Denied", 2: "Allowed", 3: "Limited"][row.auth_value] ?? "Unknown"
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
      guard let data = try? Tool.run("/usr/bin/pluginkit", ["-m", "-p", type]) else { continue }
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
  @State private var tab = 0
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
        Button("System Settings…") {
          NSWorkspace.shared.open(
            URL(
              string: tab == 2
                ? "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
                : "x-apple.systempreferences:com.apple.preference.security?Privacy")!)
        }.buttonStyle(.bordered)
        Button("Refresh") { refresh = UUID() }.buttonStyle(ActionStyle()).disabled(loading)
      }
      Picker("Audit", selection: $tab) {
        ForEach(titles.indices, id: \.self) { i in Text(titles[i]).tag(i) }
      }.labelsHidden().pickerStyle(.segmented)
      Text(notes[tab]).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      let rows = entries.filter {
        query.isEmpty || ($0.name + " " + $0.detail).localizedCaseInsensitiveContains(query)
      }
      HStack {
        Text("\(rows.count) entries").fontWeight(.semibold)
        Spacer()
        if loading { ProgressView().controlSize(.small) }
        TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 220)
      }
      ScrollView {
        LazyVStack(spacing: 0) {
          if rows.isEmpty && !loading {
            Text(error.isEmpty ? "No accessible matches" : error).padding(32).foregroundStyle(
              Color.muted)
          }
          ForEach(rows) { row in
            HStack(spacing: 12) {
              Image(systemName: ["app", "hand.raised", "bolt", "puzzlepiece.extension"][tab]).font(
                .title3
              ).foregroundStyle(Color.sea)
              VStack(alignment: .leading, spacing: 5) {
                Text(row.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                Text(row.detail).foregroundStyle(Color.muted).lineLimit(2).font(.callout)
                  .textSelection(.enabled)
              }
              Spacer()
              if let path = row.path {
                Button {
                  NSWorkspace.shared.activateFileViewerSelecting([path])
                } label: {
                  Image(systemName: "magnifyingglass")
                }.help("Reveal in Finder")
              }
            }.padding(14).help(row.detail)
            Divider()
          }
        }
      }.panel()
    }.onChange(of: tab) { _, _ in
      query = ""
      refresh = UUID()
    }.task(id: refresh) {
      let index = tab
      loading = true
      error = ""
      entries = []
      do {
        let result = try await Task.detached(priority: .utility) { () throws -> [AuditEntry] in
          let list: [AuditEntry]
          switch index {
          case 0: list = Audit.declarations()
          case 1: list = try Audit.grants()
          case 2: list = Audit.jobs()
          default: list = Audit.extensions()
          }
          return list.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }.value
        if !Task.isCancelled { entries = result }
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
