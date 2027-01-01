import SwiftUI

// Release discovery is deliberately separate from Change and Maintenance.install.
// No local metadata or response field can choose a host or supply an installer.
enum ReleasePublisher: String, CaseIterable, Identifiable, Sendable {
  case firefox = "Firefox"
  case chrome = "Google Chrome"
  case keepass = "KeePassXC"
  case obsidian = "Obsidian"
  case signal = "Signal"
  case code = "Visual Studio Code"

  var id: String { rawValue }
  var bundleID: String {
    switch self {
    case .firefox: "org.mozilla.firefox"
    case .chrome: "com.google.Chrome"
    case .keepass: "org.keepassxc.keepassxc"
    case .obsidian: "md.obsidian"
    case .signal: "org.whispersystems.signal-desktop"
    case .code: "com.microsoft.VSCode"
    }
  }

  var feed: URL {
    let endpoint: String
    switch self {
    case .firefox:
      endpoint = "https://product-details.mozilla.org/1.0/firefox_versions.json"
    case .chrome:
      endpoint = "https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=Mac&num=1"
    case .code:
      endpoint = "https://update.code.visualstudio.com/api/releases/stable"
    case .keepass:
      endpoint = "https://api.github.com/repos/keepassxreboot/keepassxc/releases/latest"
    case .obsidian:
      endpoint = "https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest"
    case .signal:
      endpoint = "https://api.github.com/repos/signalapp/Signal-Desktop/releases/latest"
    }
    return URL(string: endpoint)!
  }

  var review: URL {
    let page: String
    switch self {
    case .firefox: page = "https://www.mozilla.org/firefox/releases/"
    case .chrome: page = "https://www.google.com/chrome/update/"
    case .code: page = "https://code.visualstudio.com/updates"
    case .keepass: page = "https://github.com/keepassxreboot/keepassxc/releases/latest"
    case .obsidian: page = "https://github.com/obsidianmd/obsidian-releases/releases/latest"
    case .signal: page = "https://github.com/signalapp/Signal-Desktop/releases/latest"
    }
    return URL(string: page)!
  }

  struct Version: Comparable, Sendable {
    let text: String
    private let parts: [Int]
    init?(_ input: String) {
      guard input.utf8.count <= 40 else { return nil }
      let numbers = input.hasPrefix("v") ? String(input.dropFirst()) : input
      guard numbers.utf8.count <= 39 else { return nil }
      let components = numbers.split(separator: ".", omittingEmptySubsequences: false)
      guard (2...4).contains(components.count) else { return nil }
      var values = [Int]()
      for part in components {
        guard part.count <= 9, part.utf8.allSatisfy({ (48...57).contains($0) }),
          let n = Int(part)
        else { return nil }
        values.append(n)
      }
      text = numbers
      parts = values + Array(repeating: 0, count: 4 - values.count)
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.parts == rhs.parts }
  }

  struct Installed: Identifiable, Sendable {
    let publisher: ReleasePublisher
    let url: URL
    let version: Version
    var id: String { url.path }
  }

  // Inspect only known bundle paths. Ignore Store receipts and linked metadata.
  static func inventory(
    in roots: [URL],
    metadata: (URL) -> Data? = { url in
      guard FileManager.default.fileExists(atPath: url.path),
        !FileManager.default.fileExists(atPath: url.path + "/Contents/_MASReceipt/receipt")
      else { return nil }
      return try? Rollback.metadata(url)
    }
  ) -> [Installed] {
    var found = [Installed]()
    for publisher in allCases {
      for root in roots {
        let url = root.appendingPathComponent(publisher.rawValue + ".app", isDirectory: true)
        guard !Task.isCancelled else { return [] }
        guard let data = metadata(url),
          let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
            as? [String: Any],
          plist["CFBundleIdentifier"] as? String == publisher.bundleID,
          let raw = plist["CFBundleShortVersionString"] as? String,
          let version = Version(raw)
        else { continue }
        found.append(Installed(publisher: publisher, url: url, version: version))
      }
    }
    return found
  }

  static let byteLimit = 256 * 1024
  func release(in data: Data) -> Version? {
    guard data.count <= Self.byteLimit else { return nil }
    let decoder = JSONDecoder()
    switch self {
    case .chrome:
      struct Build: Decodable { let channel, platform, version: String }
      guard let builds = try? decoder.decode([Build].self, from: data), builds.count == 1,
        let build = builds.first, build.channel == "Stable", build.platform == "Mac"
      else { return nil }
      return Version(build.version)
    case .code:
      guard let tags = try? decoder.decode([String].self, from: data), let tag = tags.first
      else { return nil }
      return Version(tag)
    case .firefox:
      struct Builds: Decodable {
        let stable: String
        enum CodingKeys: String, CodingKey { case stable = "LATEST_FIREFOX_VERSION" }
      }
      guard let builds = try? decoder.decode(Builds.self, from: data) else { return nil }
      return Version(builds.stable)
    case .keepass, .signal, .obsidian:
      struct Release: Decodable {
        let tag: String
        let draft, prerelease: Bool
        enum CodingKeys: String, CodingKey {
          case tag = "tag_name"
          case draft, prerelease
        }
      }
      guard let release = try? decoder.decode(Release.self, from: data),
        !release.draft, !release.prerelease
      else { return nil }
      return Version(release.tag)
    }
  }

  private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
      completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
  }

  static func fetch(_ publisher: ReleasePublisher) async throws -> Data {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 8
    config.timeoutIntervalForResource = 12
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: publisher.feed)
    request.setValue("Lightning-McClean", forHTTPHeaderField: "User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
      http.url == publisher.feed, http.expectedContentLength <= byteLimit
    else { throw URLError(.badServerResponse) }
    var data = Data()
    for try await byte in bytes {
      guard data.count < byteLimit else { throw URLError(.dataLengthExceedsMaximum) }
      if data.count.isMultiple(of: 4096) { try Task.checkCancellation() }
      data.append(byte)
    }
    return data
  }

  enum Result: Equatable, Sendable {
    case latest(Version)
    case unavailable
  }

  // One request per selected product, even with a second copy in ~/Applications.
  static func check(
    installed: [Installed], selection: Set<ReleasePublisher>,
    fetch: @Sendable (ReleasePublisher) async throws -> Data = { try await Self.fetch($0) },
    didCheck: @MainActor (ReleasePublisher, Result) -> Void
  ) async {
    var pending = selection
    for item in installed where pending.remove(item.publisher) != nil {
      guard !Task.isCancelled else { return }
      let data = try? await fetch(item.publisher)
      guard !Task.isCancelled else { return }
      let latest = data.flatMap(item.publisher.release)
      await didCheck(item.publisher, latest.map(Result.latest) ?? .unavailable)
    }
  }
}

struct VendorUpdates: View {
  @Environment(\.dismiss) private var dismiss
  @State private var installed = [ReleasePublisher.Installed]()
  @State private var selected = Set<ReleasePublisher>()
  @State private var results = [ReleasePublisher: ReleasePublisher.Result]()
  @State private var loading = true
  @State private var checking = false
  @State private var revision = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Publisher releases").sectionTitle()
      Text(
        "Choose apps to compare with public stable versions. Each selected site can see your IP address and which app you check. Installed versions stay on this Mac."
      )
      .foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      if loading {
        WorkflowState(
          symbol: "shippingbox", title: "Looking for supported apps", detail: "", loading: true
        )
        .panel()
      } else if installed.isEmpty {
        WorkflowState(
          symbol: "app.dashed", title: "No supported apps found",
          detail: "Looks in Applications and ~/Applications for "
            + ReleasePublisher.allCases.map(\.rawValue).joined(separator: ", ")
            + ". App Store copies use the App Store."
        )
        .panel()
      } else {
        ScrollView {
          VStack(spacing: 0) {
            ForEach(ReleasePublisher.allCases) { app in
              let copies = installed.filter { $0.publisher == app }
              if !copies.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                  HStack {
                    Toggle(
                      app.rawValue,
                      isOn: Binding(
                        get: { selected.contains(app) },
                        set: { if $0 { selected.insert(app) } else { selected.remove(app) } }
                      )
                    ).toggleStyle(.checkbox).fontWeight(.medium).disabled(checking)
                    Text(app.feed.host ?? "").font(.caption).foregroundStyle(Color.muted)
                    Spacer()
                    Link("Publisher ↗", destination: app.review).foregroundStyle(Color.sea)
                      .accessibilityLabel("Open \(app.rawValue) release page")
                  }
                  ForEach(copies) { copy in
                    HStack {
                      Text(copy.version.text).monospacedDigit()
                      if copies.count > 1 {
                        Text(shortPath(copy.url.deletingLastPathComponent().path))
                          .lineLimit(1).truncationMode(.middle)
                      }
                      Spacer()
                      switch results[app] {
                      case .latest(let version):
                        Text(
                          copy.version < version
                            ? "Newer release · \(version.text)"
                            : copy.version == version
                              ? "Matches stable release" : "Ahead of stable · \(version.text)"
                        )
                        .foregroundStyle(copy.version < version ? Color.sea : Color.muted)
                      case .unavailable:
                        Text("Check failed").foregroundStyle(Color.caution)
                      case nil:
                        Text(checking && selected.contains(app) ? "Checking…" : "Unchecked")
                      }
                    }.font(.callout).foregroundStyle(Color.muted).padding(.leading, 21)
                  }
                }.padding(13)
                Divider()
              }
            }
          }
        }.listSurface()
      }
      Text(
        "Bundle versions only. In-app patches and special channels may differ. Install through the app’s updater or its original package manager."
      )
      .font(.caption).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        Spacer()
        if checking {
          ProgressView().controlSize(.small)
          Button("Cancel check") {
            checking = false
            revision += 1
          }.buttonStyle(.bordered)
        } else {
          Button("Check selected (\(selected.count))") {
            for app in selected { results[app] = nil }
            checking = true
            revision += 1
          }.buttonStyle(ActionStyle()).disabled(selected.isEmpty)
        }
      }
    }.padding(24).frame(width: 556, height: 498).sheetSurface()
      .task {
        let apps = await Task.detached(priority: .utility) {
          ReleasePublisher.inventory(in: [
            URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications"),
          ])
        }.value
        guard !Task.isCancelled else { return }
        installed = apps
        loading = false
      }
      .task(id: revision) {
        guard checking else { return }
        let run = revision
        await ReleasePublisher.check(installed: installed, selection: selected) { app, result in
          if checking && revision == run { results[app] = result }
        }
        if revision == run { checking = false }
      }
  }
}
