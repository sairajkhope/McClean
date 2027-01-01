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
    try RemoteAccount(provider).request(provider, args)
  }
  static func location(_ p: Provider, _ parts: [String]) throws -> String {
    guard
      parts.allSatisfy({
        !$0.isEmpty && !$0.contains("/") && $0 != "." && $0 != ".."
          && !$0.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
      })
    else { throw ToolError("Invalid cloud path.") }
    return p.prefix + parts.joined(separator: "/")
  }
  static func list(
    _ provider: Provider, _ path: [String], run: (Provider, [String]) throws -> Data = request
  ) throws -> [RemoteFile] {
    let data = try run(provider, ["lsjson", location(provider, path)])
    let rows = try JSONDecoder().decode([RemoteFile].self, from: data)
    var names = Set<String>()
    var ids = Set<String>()
    guard
      rows.allSatisfy({ $0.valid && names.insert($0.Name).inserted && ids.insert($0.id).inserted })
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
    guard !files.isEmpty, Set(files.map(\.id)).count == files.count,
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
  @Published var rows = [RemoteFile]() { didSet { filter() } }
  private(set) var visible = [RemoteFile]()
  @Published private(set) var loaded = false
  @Published var selection = Set<String>()
  @Published var busy = false
  @Published var tip = "Connect a provider or browse a linked account."
  @Published var query = "" { didSet { filter() } }
  @Published var prompt = ""
  @Published var hasTool = Remote.executable != nil
  @Published private(set) var accounts = [RemoteAccount]()
  @Published private(set) var active: RemoteAccount?
  @Published var nickname = ""
  var linked: Bool { active != nil }
  var label: String { nickname.trimmingCharacters(in: .whitespacesAndNewlines) }
  var validLabel: Bool { RemoteAccount.accepts(label, among: accounts) }
  var chosen: [RemoteFile] { rows.filter { selection.contains($0.id) } }

  private func filter() {
    visible = query.isEmpty ? rows : rows.filter { $0.Name.localizedCaseInsensitiveContains(query) }
  }

  func refreshConnection() {
    guard !busy else { return }
    hasTool = Remote.executable != nil
    let candidates = RemoteAccount.discover(provider)
    if candidates != accounts {
      accounts = candidates
      select(candidates.first { $0.id == active?.id } ?? candidates.first)
    }
  }

  func reset() {
    guard !busy else { return }
    accounts = RemoteAccount.discover(provider)
    select(accounts.first)
  }

  func select(_ account: RemoteAccount?) {
    guard !busy, account == nil || account?.provider == provider else { return }
    active = account
    loaded = false
    path = []
    rows = []
    selection = []
    query = ""
    prompt = ""
    nickname = ""
    tip = linked ? "Refresh to load this account." : "Sign in with your provider to continue."
  }

  func add() {
    nickname = ""
    prompt = "Connect"
  }

  func perform(_ command: String, folder: [String]? = nil) {
    guard !busy, command != "Remove" || !selection.isEmpty else { return }
    let p = provider
    let folder = command == "Connect" ? [] : (folder ?? path)
    let target: RemoteAccount
    if command == "Connect" {
      guard validLabel else { return }
      target = RemoteAccount(p, key: UUID(), label: label)
    } else if command == "Install" {
      target = RemoteAccount(p)
    } else {
      guard let active, active.provider == p else { return }
      target = active
    }
    let items = command == "Remove" ? chosen : []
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
            try target.disconnect()
            return (
              [],
              "Local credentials removed. Revoke access with the provider to invalidate its grant."
            )
          }
          if command == "Connect" {
            try target.connect()
            return ([], "Connected. Refresh to browse your account.")
          }
          if command == "Remove" {
            let count = try Remote.remove(p, folder, files: items, run: target.request)
            return ([], "\(count) removed · Refresh to check other changes")
          }
          let list = try Remote.list(p, folder, run: target.request)
          return (list, "\(list.count) entries · largest files first")
        }.value
        busy = false
        hasTool = Remote.executable != nil
        if command == "Connect" || command == "Disconnect" || command == "Install" {
          accounts = RemoteAccount.discover(provider)
          select(accounts.first { $0.id == target.id } ?? accounts.first)
        } else if command == "Remove" {
          let removed = Set(items.map(\.id))
          rows.removeAll { removed.contains($0.id) }
        } else {
          if path != folder { query = "" }
          path = folder
          rows = result.0
          loaded = true
        }
        selection = []
        tip = result.1
      } catch {
        busy = false
        if let partial = error as? PartialRemoteRemoval {
          rows.removeAll { partial.removed.contains($0.id) }
        }
        if command == "Disconnect" { reset() }
        if command == "Remove" { selection = [] }
        tip = error.localizedDescription
      }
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
          if account.hasTool {
            Button("Refresh") { account.perform("Refresh") }.buttonStyle(ActionStyle())
          } else {
            Button("Install rclone") { account.prompt = "Install" }.buttonStyle(ActionStyle())
          }
        }
      }
      Picker("Provider", selection: $account.provider) {
        ForEach(Provider.allCases, id: \.self) { p in Text(p.rawValue).tag(p) }
      }.labelsHidden().pickerStyle(.segmented).onChange(of: account.provider) { _, _ in
        account.reset()
      }
      if let active = account.active {
        HStack(spacing: 10) {
          Picker(
            "Account",
            selection: Binding(
              get: { active.id },
              set: { id in
                account.select(account.accounts.first { $0.id == id })
              })
          ) {
            ForEach(account.accounts) { item in Text(item.label).tag(item.id) }
          }.pickerStyle(.menu).buttonStyle(.bordered)
            .frame(maxWidth: 270, alignment: .leading).help(
              "Switching accounts clears the selection")
          Button("Add Account…") { account.add() }.buttonStyle(.bordered).disabled(!account.hasTool)
          Spacer()
          Button {
            account.prompt = "Search"
          } label: {
            Label("Search Subfolders", systemImage: "magnifyingglass")
          }.buttonStyle(.bordered).disabled(!account.hasTool || !account.selection.isEmpty)
            .help(
              account.selection.isEmpty
                ? "Search paths or find duplicate candidates"
                : "Clear the selection before searching subfolders")
        }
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
            if account.hasTool { account.add() } else { account.prompt = "Install" }
          }.buttonStyle(ActionStyle())
        }.frame(maxWidth: .infinity, maxHeight: .infinity).panel()
      } else {
        HStack {
          Button {
            account.perform("Browse", folder: Array(account.path.dropLast()))
          } label: {
            Image(systemName: "arrow.up")
          }.buttonStyle(TileStyle()).disabled(account.path.isEmpty).accessibilityLabel(
            "Parent folder"
          ).help("Parent folder")
          Text("/" + account.path.joined(separator: "/")).lineLimit(1).truncationMode(.middle)
          Spacer()
          SearchBox(prompt: "Search this folder", query: $account.query).frame(width: 185)
        }
        let visible = account.visible
        let hidden =
          account.selection.isEmpty || account.query.isEmpty
          ? 0
          : account.selection.count
            - visible.reduce(0) { $0 + (account.selection.contains($1.id) ? 1 : 0) }
        if visible.isEmpty {
          WorkflowState(
            symbol: "icloud",
            title: account.busy
              ? "Loading…"
              : !account.loaded
                ? "Ready to browse" : account.rows.isEmpty ? "Empty folder" : "No matching files",
            detail: account.busy
              ? ""
              : !account.loaded
                ? "Refresh to load this account."
                : account.rows.isEmpty
                  ? "There are no entries here." : "Clear the search to see this folder.",
            loading: account.busy
          ).panel()
        } else {
          ScrollView {
            LazyVStack(spacing: 0) {
              ForEach(visible) { row in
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
                      if row.remoteID?.isEmpty != false {
                        Text("Read only").font(.caption).foregroundStyle(Color.muted)
                      }
                      Text(row.Size < 0 ? "Unknown" : size(row.Size)).monospacedDigit()
                        .foregroundStyle(Color.muted)
                    }
                  }.padding(14).background(
                    account.selection.contains(row.id) ? Color.selected : .clear
                  ).contentShape(Rectangle())
                }.buttonStyle(TileStyle()).disabled(!row.IsDir && row.remoteID?.isEmpty != false)
                Divider()
              }
            }
          }.listSurface()
        }
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text("Remote changes affect all synced devices.").foregroundStyle(Color.muted)
            if hidden > 0 {
              Text("\(hidden) selected outside this search").foregroundStyle(Color.caution)
            }
          }
          if !account.selection.isEmpty {
            Button("Clear") { account.selection = [] }.buttonStyle(.bordered)
          }
          Spacer()
          Button("Review Selection (\(account.selection.count))") { account.prompt = "Remove" }
            .buttonStyle(ActionStyle()).disabled(account.selection.isEmpty)
        }
      }
    }.disabled(account.busy).onAppear { account.refreshConnection() }
      .sheet(
        isPresented: Binding(
          get: { !account.prompt.isEmpty }, set: { if !$0 { account.prompt = "" } })
      ) {
        if account.prompt == "Search", let active = account.active {
          RemoteSearchView(account: active, base: account.path) { folder in
            account.prompt = ""
            if active == account.active { account.perform("Browse", folder: folder) }
          }
        } else {
          confirmation
        }
      }
  }

  private var confirmation: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(account.prompt + " · " + account.provider.rawValue).sectionTitle()
      if let active = account.active, ["Remove", "Disconnect"].contains(account.prompt) {
        Label(active.label, systemImage: "person.crop.circle").foregroundStyle(Color.sea)
      }
      switch account.prompt {
      case "Install":
        Text(
          "Download and install the optional rclone command-line tool with Homebrew. This also installs required dependencies."
        )
      case "Connect":
        TextField("Account nickname, such as Personal or Work", text: $account.nickname)
          .textFieldStyle(.roundedBorder)
        if !account.validLabel {
          Text("Use a unique nickname up to 40 characters. It stays on this Mac.")
            .foregroundStyle(Color.muted).font(.callout)
        }
        Text(
          "Your browser will open for authorization. The provider will grant rclone access to list and manage files. No file is deleted during setup."
        )
      case "Disconnect":
        Text("Remove this account’s local credentials? Cloud files stay in place.")
      case "Remove":
        Text(
          "This deletes the selected files directly on the provider, including shared items. Other devices are affected. Recovery may be unavailable. Check all paths before continuing."
        )
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(account.chosen) { r in
              Text("/" + (account.path + [r.Name]).joined(separator: "/")).textSelection(
                .enabled)
            }
          }
        }.frame(maxHeight: 220)
      default:
        EmptyView()
      }
      HStack {
        Spacer()
        Button("Cancel") { account.prompt = "" }.keyboardShortcut(.cancelAction)
        Button(account.prompt == "Remove" ? "Delete from Cloud" : account.prompt) {
          let action = account.prompt
          account.prompt = ""
          account.perform(action)
        }.buttonStyle(ActionStyle(color: account.prompt == "Remove" ? .destructive : .citron))
          .disabled(account.prompt == "Connect" && !account.validLabel)
      }
    }.padding(24).frame(width: 500).sheetSurface()
  }
}
