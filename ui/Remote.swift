import SwiftUI

enum Provider: String, CaseIterable, Sendable {
  case drive = "Google Drive"
  case dropbox = "Dropbox"
  case onedrive = "OneDrive"
  var backend: String {
    switch self {
    case .drive: "drive"
    case .dropbox: "dropbox"
    case .onedrive: "onedrive"
    }
  }
  var config: URL { Background.support.appendingPathComponent("Accounts/" + backend + ".conf") }
  var linked: Bool { FileManager.default.fileExists(atPath: config.path) }
  func disconnect() throws {
    try Background.prepare(config.deletingLastPathComponent())
    for url in [config.appendingPathExtension("old"), config]
    where FileManager.default.fileExists(atPath: url.path) {
      try Background.secure(url)
      guard unlink(url.path) == 0 else { throw ToolError("Could not disconnect account.") }
    }
  }
  var prefix: String { "mcclean-" + backend + ":" }
}

struct RemoteFile: Codable, Identifiable, Equatable, Sendable {
  let Name: String, Size: Int64, ModTime: String, IsDir: Bool
  let remoteID: String?
  enum CodingKeys: String, CodingKey {
    case Name, Size, ModTime, IsDir
    case remoteID = "ID"
  }
  var id: String { remoteID ?? Name }
  var valid: Bool {
    !Name.isEmpty && Name != "." && Name != ".." && !Name.contains("/")
      && !Name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
  }
}

struct PartialRemoteRemoval: LocalizedError {
  let removed: Set<String>
  let errorDescription: String?
}

enum Remote {
  static var executable: String? {
    ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"].first {
      FileManager.default.isExecutableFile(atPath: $0)
    }
  }
  static func request(_ provider: Provider, _ args: [String]) throws -> Data {
    guard let exe = executable else { throw ToolError("Install rclone to use direct accounts.") }
    try Background.prepare(provider.config.deletingLastPathComponent())
    try Background.secure(provider.config, allowMissing: args.first == "config")
    try Background.secure(provider.config.appendingPathExtension("old"), allowMissing: true)
    let timeout: Double = args.first == "config" ? 300 : 90
    let (code, data) = try Tool.command(
      exe,
      args + [
        "--config", provider.config.path, "--retries", "1", "--low-level-retries", "2", "--timeout",
        "30s", "--ask-password=false",
      ], brew: true, timeout: timeout)
    guard code == 0 else {
      throw ToolError(
        "The provider could not complete the request. Check access, your connection or reconnect the account."
      )
    }
    return data
  }
  static func connect(_ p: Provider) throws {
    guard !p.linked else { throw ToolError("Account already linked.") }
    do {
      _ = try request(
        p,
        [
          "config", "create", String(p.prefix.dropLast()), p.backend, "config_is_local=true",
          "--no-output",
        ])
      try Background.secure(p.config)
      _ = try request(p, ["lsjson", p.prefix, "--stat"])
    } catch {
      try? p.disconnect()
      throw error
    }
  }
  static func location(_ p: Provider, _ parts: [String]) throws -> String {
    guard
      parts.allSatisfy({
        !$0.isEmpty && !$0.contains("/") && $0 != "." && $0 != ".." && !$0.contains("\0")
      })
    else { throw ToolError("Invalid cloud path.") }
    return p.prefix + parts.joined(separator: "/")
  }
  static func list(
    _ provider: Provider, _ path: [String], run: (Provider, [String]) throws -> Data = request
  ) throws -> [RemoteFile] {
    let data = try run(provider, ["lsjson", location(provider, path)])
    let rows = try JSONDecoder().decode([RemoteFile].self, from: data)
    let names = Dictionary(grouping: rows, by: { $0.Name })
    let ids = Dictionary(grouping: rows, by: { $0.id })
    guard rows.allSatisfy({ $0.valid && names[$0.Name]?.count == 1 && ids[$0.id]?.count == 1 })
    else {
      throw ToolError(
        "Ambiguous or unsupported file names in this folder. Review them on the provider’s site.")
    }
    return rows.sorted { a, b in
      a.IsDir != b.IsDir ? a.IsDir : a.Size != b.Size ? a.Size > b.Size : a.Name < b.Name
    }
  }
  static func remove(
    _ provider: Provider, _ path: [String], files: [RemoteFile],
    run: (Provider, [String]) throws -> Data = request
  ) throws -> Int {
    guard !files.isEmpty,
      files.allSatisfy({ !$0.IsDir && $0.valid && $0.remoteID?.isEmpty == false })
    else { throw ToolError("Only individual files with stable IDs can be removed.") }
    var done = 0
    do {
      let fresh = try list(provider, path, run: run)
      let indexed = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
      guard files.allSatisfy({ indexed[$0.id] == $0 }) else {
        throw ToolError("Files changed. Refresh the folder.")
      }
      for file in files {
        let item = try location(provider, path + [file.Name])
        let now = try JSONDecoder().decode(
          RemoteFile.self, from: run(provider, ["lsjson", item, "--stat"]))
        guard now == file else { throw ToolError("Item changed.") }
        var command = ["deletefile", item]
        if provider == .drive { command.append("--drive-use-trash=true") }
        _ = try run(provider, command)
        done += 1
      }
    } catch {
      let message =
        "Confirmed \(done) of \(files.count) removals. Refresh before retrying. \(error.localizedDescription)"
      if done > 0 {
        throw PartialRemoteRemoval(
          removed: Set(files.prefix(done).map(\.id)), errorDescription: message)
      }
      throw ToolError(message)
    }
    return done
  }
}

@MainActor final class RemoteModel: ObservableObject {
  @Published var provider = Provider.drive
  @Published var path = [String]()
  @Published var rows = [RemoteFile]()
  @Published var selection = Set<String>()
  @Published var busy = false
  @Published var tip = "Connect a provider or browse a linked account."
  @Published var query = ""
  @Published var prompt = ""
  @Published var hasTool = Remote.executable != nil
  var chosen: [RemoteFile] { rows.filter { selection.contains($0.id) } }
  var linked: Bool { provider.linked }
  func reset() {
    path = []
    rows = []
    selection = []
    query = ""
    tip = linked ? "Refresh to load this account." : "Sign in with your provider to continue."
  }
  func perform(_ command: String, folder: [String]? = nil) {
    guard !busy else { return }
    let p = provider
    let folder = folder ?? path
    let items = chosen
    busy = true
    tip =
      command == "Connect"
      ? "Finish sign-in in your browser. This can take a few minutes." : "Working…"
    Task {
      do {
        let result = try await Task.detached(priority: .utility) { () -> ([RemoteFile], String) in
          if command == "Install" {
            guard let brew = Updates.brew else {
              throw ToolError("Install rclone in /opt/homebrew/bin or /usr/local/bin.")
            }
            _ = try Tool.run(brew, ["install", "--formula", "rclone"], brew: true)
            return ([], "Connector installed. Select a provider to sign in.")
          }
          if command == "Disconnect" {
            try p.disconnect()
            return (
              [],
              "Local credentials removed. Revoke access with the provider to invalidate its grant."
            )
          }
          if command == "Connect" { try Remote.connect(p) }
          if command == "Remove" {
            let count = try Remote.remove(p, folder, files: items)
            return ([], "\(count) removed · Refresh to check other changes")
          }
          let list = try Remote.list(p, folder)
          return (list, "\(list.count) entries · largest files first")
        }.value
        hasTool = Remote.executable != nil
        if command == "Remove" {
          let removed = Set(items.map(\.id))
          rows.removeAll { removed.contains($0.id) }
        } else {
          rows = result.0
        }
        tip = result.1
        if path != folder || command == "Disconnect" { query = "" }
        path = command == "Disconnect" ? [] : folder
        selection = []
      } catch {
        tip = error.localizedDescription
        if let partial = error as? PartialRemoteRemoval {
          rows.removeAll { partial.removed.contains($0.id) }
        }
        if command == "Disconnect" { rows = [] }
        selection = []
      }
      busy = false
    }
  }
}
struct RemoteView: View {
  @EnvironmentObject var account: RemoteModel
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Text("Cloud Accounts").heading()
        Spacer()
        if account.busy { ProgressView().controlSize(.small) }
        if account.linked {
          Button("Disconnect") { account.prompt = "Disconnect" }.buttonStyle(.bordered)
          Button("Refresh") { account.perform("Refresh") }.buttonStyle(ActionStyle())
        }
      }
      Picker("Provider", selection: $account.provider) {
        ForEach(Provider.allCases, id: \.self) { p in Text(p.rawValue).tag(p) }
      }.labelsHidden().pickerStyle(.segmented).onChange(of: account.provider) { _, _ in
        account.reset()
      }
      Text(account.tip).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      if !account.linked {
        VStack(spacing: 17) {
          Image(systemName: "externaldrive.connected.to.line.below").font(.system(size: 40))
            .foregroundStyle(Color.sea)
          Text("Browse \(account.provider.rawValue) directly").sectionTitle()
          Text(
            "List files without syncing them to this Mac. The optional rclone connector runs only when needed. Account tokens are stored in a private local configuration file."
          ).foregroundStyle(Color.muted).multilineTextAlignment(.center).frame(maxWidth: 440)
          Button(
            account.hasTool
              ? "Connect \(account.provider.rawValue)" : "Install rclone with Homebrew"
          ) {
            account.prompt = account.hasTool ? "Connect" : "Install"
          }.buttonStyle(ActionStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity).panel()
      } else {
        HStack {
          Button {
            account.perform("Browse", folder: Array(account.path.dropLast()))
          } label: {
            Image(systemName: "arrow.up")
          }.disabled(account.path.isEmpty)
          Text("/" + account.path.joined(separator: "/")).lineLimit(1).truncationMode(.middle)
          Spacer()
          TextField("Search this folder", text: $account.query).frame(width: 185)
        }
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(
              account.rows.filter {
                account.query.isEmpty || $0.Name.localizedCaseInsensitiveContains(account.query)
              }
            ) { row in
              Button {
                if row.IsDir {
                  account.perform("Browse", folder: account.path + [row.Name])
                } else if !account.selection.insert(row.id).inserted {
                  account.selection.remove(row.id)
                }
              } label: {
                HStack {
                  Image(
                    systemName: row.IsDir
                      ? "folder.fill"
                      : account.selection.contains(row.id) ? "checkmark.square.fill" : "square"
                  ).foregroundStyle(Color.sea)
                  Text(row.Name).lineLimit(1).truncationMode(.middle)
                  Spacer()
                  if row.IsDir {
                    Image(systemName: "chevron.right")
                  } else {
                    Text(size(row.Size)).foregroundStyle(Color.muted)
                  }
                }.padding(14).contentShape(Rectangle())
              }.disabled(!row.IsDir && row.remoteID?.isEmpty != false)
              Divider()
            }
          }
        }.panel()
        HStack {
          Text("Remote changes affect all synced devices.").foregroundStyle(Color.muted)
          Spacer()
          Button("Review \(account.selection.count) files") { account.prompt = "Remove" }
            .buttonStyle(ActionStyle()).disabled(account.selection.isEmpty)
        }
      }
    }.disabled(account.busy)
      .sheet(
        isPresented: Binding(
          get: { !account.prompt.isEmpty }, set: { if !$0 { account.prompt = "" } })
      ) {
        VStack(alignment: .leading, spacing: 16) {
          Text(account.prompt + " · " + account.provider.rawValue).sectionTitle()
          switch account.prompt {
          case "Install":
            Text(
              "Download and install the optional rclone command-line tool with Homebrew. This also installs required dependencies."
            )
          case "Connect":
            Text(
              "Your browser will open for authorization. The provider will grant rclone access to list and manage files. No file is deleted during setup."
            )
          case "Disconnect":
            Text("Remove this account’s local credentials? Cloud files stay in place.")
          default:
            Text(
              "This deletes the selected files directly on the provider, including shared items. Other devices are affected. Recovery may be unavailable. Check all paths before continuing."
            )
            ScrollView {
              VStack(alignment: .leading, spacing: 8) {
                ForEach(account.chosen) { r in
                  Text("/" + (account.path + [r.Name]).joined(separator: "/")).textSelection(
                    .enabled)
                }
              }
            }.frame(maxHeight: 220)
          }
          HStack {
            Spacer()
            Button("Cancel") { account.prompt = "" }.keyboardShortcut(.cancelAction)
            Button(account.prompt == "Remove" ? "Delete from Cloud" : account.prompt) {
              let action = account.prompt
              account.prompt = ""
              account.perform(action)
            }.buttonStyle(ActionStyle(color: account.prompt == "Remove" ? .red : .sea))
          }
        }.padding(24).frame(width: 500).preferredColorScheme(.light)
      }
  }
}
