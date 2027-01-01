import CryptoKit
import Darwin
import SwiftUI

// Entirely on demand. Metadata is ephemeral and never enters Model.selected.
enum EnvironmentInventory {
  enum Scope: String, CaseIterable, Sendable {
    case runtimes = "Runtimes"
    case devices = "SDKs & devices"
    case models = "Model files"

    var note: String {
      switch self {
      case .runtimes:
        "Rust, Python and Node.js installations. Project environments are also in Projects."
      case .devices: "Apple and Android SDKs and virtual devices. Manage these in their own tools."
      case .models:
        "Compare Ollama, Hugging Face and LM Studio files. Shared layers are counted once."
      }
    }
  }

  enum Provider: String, Sendable {
    case rust = "Rust · rustup"
    case python = "Python · pyenv"
    case virtual = "Python · virtualenv"
    case conda = "Python · Conda"
    case node = "Node.js · nvm"
    case volta = "Node.js · Volta"
    case fnm = "Node.js · fnm"
    case apple = "Apple SDK"
    case simulator = "Apple Simulator"
    case android = "Android SDK"
    case emulator = "Android Emulator"
    case hub = "Hugging Face"
    case studio = "LM Studio"
    case ollama = "Ollama"

    // Never turn a provider name, path or tag from disk into a shell command.
    var inspection: String? {
      switch self {
      case .rust: "rustup toolchain list"
      case .python: "pyenv versions"
      case .conda: "conda env list"
      case .node: "nvm ls"
      case .volta: "volta list all"
      case .fnm: "fnm list"
      case .apple: "xcodebuild -showsdks"
      case .simulator: "xcrun simctl list devices"
      case .studio: "lms ls"
      case .ollama: "ollama list"
      default: nil
      }
    }

    var guide: String {
      switch self {
      case .rust:
        "Run rustup toolchain list and check rust-toolchain files in your projects before making changes with rustup."
      case .python:
        "Use pyenv versions and check project .python-version files before changing interpreters."
      case .virtual:
        "Keep a dependency list and confirm this environment is no longer in use. Review project environments under Projects."
      case .conda:
        "Check conda env list and export any required environment before making changes through Conda."
      case .node:
        "Use nvm ls to review versions. Check the default alias and your projects’ .nvmrc files."
      case .volta:
        "Review volta list all and your projects’ package.json files before changing versions."
      case .fnm: "Review fnm list and project version files before changing versions."
      case .apple:
        "Review platforms in Xcode settings. SDKs are part of a developer installation and should stay together."
      case .simulator:
        "Use Xcode → Window → Devices and Simulators. Removing a simulator also removes its apps and data."
      case .android, .emulator:
        "Open Android Studio’s SDK Manager or Device Manager. Check project requirements and back up device data first."
      case .hub:
        "Use the Hugging Face cache tools to review shared snapshots. The AI models tab lists entire repositories."
      case .studio:
        "Review the file in LM Studio’s My Models. The AI models tab lists supported GGUF files."
      case .ollama:
        "Use ollama list and manage tags through Ollama. Removing a shared layer manually can break several models."
      }
    }
  }

  struct Entry: Identifiable, Sendable {
    let url: URL
    let name: String
    let provider: Provider
    let bytes: Int64
    let modified: Date
    var complete: Bool
    var identity = ""
    var group: Int?
    var verified = false
    var id: String { url.path }
  }

  struct Result: Sendable {
    var entries: [Entry] = []
    var skipped = 0
    var limited = false
    var checkedInFull = false
    var matching: Int { entries.lazy.filter { $0.group != nil }.count }
    fileprivate var discovered = 0
  }

  private static let maxRows = 1024
  private static let sampleLength = 4096
  private static let maxDiscovered = 16_384

  // Require physical, local, available files. Do not resolve a symlink into another cache.
  private static func metadata(_ url: URL, kind: mode_t) -> stat? {
    guard Background.physicalPath(url) == url.path else { return nil }
    var info = stat()
    guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == kind,
      info.st_flags & 0x4000_0000 == 0
    else { return nil }
    return info
  }

  private static func directory(_ url: URL, _ output: inout Result) -> Bool {
    var info = stat()
    if lstat(url.path, &info) != 0 && errno == ENOENT { return false }
    guard metadata(url, kind: S_IFDIR) != nil,
      (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
    else {
      output.skipped += 1
      return false
    }
    return true
  }

  private static func children(_ url: URL, _ output: inout Result) -> [URL] {
    guard !Task.isCancelled, !output.limited, directory(url, &output) else { return [] }
    guard
      let contents = FileManager.default.enumerator(
        at: url, includingPropertiesForKeys: nil,
        options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
    else {
      output.skipped += 1
      return []
    }
    var entries: [URL] = []
    for case let child as URL in contents {
      if Task.isCancelled { break }
      if output.discovered == maxDiscovered {
        output.limited = true
        break
      }
      output.discovered += 1
      entries.append(child)
    }
    return entries
  }

  private static func readMetadata(_ url: URL) -> Data? {
    guard let info = metadata(url, kind: S_IFREG), info.st_size > 0, info.st_size <= 262_144 else {
      return nil
    }
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: fd)
    defer { try? file.close() }
    var opened = stat()
    guard fstat(fd, &opened) == 0, identity(opened) == identity(info) else { return nil }
    return try? file.read(upToCount: Int(info.st_size))
  }

  static func scan(_ scope: Scope, base: URL = home, system: URL = URL(fileURLWithPath: "/"))
    async throws -> Result
  {
    try Task.checkCancellation()
    var result = Result()
    if scope == .models {
      try models(base: base, output: &result)
    } else {
      var locations: [(URL, Provider)] = []
      if scope == .runtimes {
        let roots: [(String, Provider)] = [
          (".rustup/toolchains", .rust), (".pyenv/versions", .python), (".virtualenvs", .virtual),
          (".conda/envs", .conda), ("miniconda3/envs", .conda), ("anaconda3/envs", .conda),
          (".nvm/versions/node", .node), (".volta/tools/image/node", .volta),
          (".local/share/fnm/node-versions", .fnm),
        ]
        locations = roots.map { (base.appendingPathComponent($0.0), $0.1) }
      } else {
        locations = [
          (base.appendingPathComponent("Library/Developer/CoreSimulator/Devices"), .simulator),
          (base.appendingPathComponent("Library/Android/sdk/platforms"), .android),
          (base.appendingPathComponent("Library/Android/sdk/system-images"), .android),
          (base.appendingPathComponent(".android/avd"), .emulator),
          (system.appendingPathComponent("Library/Developer/CommandLineTools/SDKs"), .apple),
        ]
        let platforms = system.appendingPathComponent(
          "Applications/Xcode.app/Contents/Developer/Platforms")
        for platform in children(platforms, &result) where platform.pathExtension == "platform" {
          locations.append((platform.appendingPathComponent("Developer/SDKs"), .apple))
        }
      }
      for (url, provider) in locations {
        try Task.checkCancellation()
        guard directory(url, &result) else { continue }
        let worker = Worker()
        do {
          let report = try await withTaskCancellationHandler {
            try worker.run(["space", url.path])
          } onCancel: {
            worker.cancel()
          }
          result.skipped += report.skipped
          for item in report.items where item.directory {
            guard result.entries.count < maxRows else {
              result.limited = true
              break
            }
            var name = item.name
            if provider == .simulator {
              guard UUID(uuidString: name) != nil else { continue }
              if let data = readMetadata(item.url.appendingPathComponent("device.plist")),
                let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                  as? [String: Any],
                let deviceName = plist["name"] as? String
              {
                name = deviceName
              }
            }
            if provider == .apple && item.url.pathExtension != "sdk" { continue }
            if provider == .emulator && item.url.pathExtension != "avd" { continue }
            result.entries.append(
              Entry(
                url: item.url, name: name, provider: provider, bytes: item.bytes,
                modified: Date(timeIntervalSince1970: Double(item.modified)),
                complete: item.complete))
          }
        } catch {
          try Task.checkCancellation()
          result.skipped += 1
        }
        if result.limited { break }
      }
    }
    try Task.checkCancellation()
    result.entries.sort { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    return result
  }

  private static func identity(_ file: stat) -> String {
    "\(file.st_dev)-\(file.st_ino)-\(file.st_size)-\(file.st_ctimespec.tv_sec)-\(file.st_ctimespec.tv_nsec)"
  }

  private struct Manifest: Decodable {
    struct Layer: Decodable { let digest, mediaType: String }
    let layers: [Layer]
  }

  private static func models(base: URL, output: inout Result) throws {
    var seen = Set<String>()
    func record(_ url: URL, name: String, provider: Provider) {
      if output.entries.count >= maxRows {
        output.limited = true
        return
      }
      guard let info = metadata(url, kind: S_IFREG) else {
        output.skipped += 1
        return
      }
      guard info.st_size > 0, seen.insert(identity(info)).inserted else { return }
      output.entries.append(
        Entry(
          url: url, name: name, provider: provider, bytes: info.st_size,
          modified: Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)), complete: true,
          identity: identity(info)))
    }

    // Ollama tags point at shared blobs. Parse local manifests rather than invoking a server.
    let ollama = base.appendingPathComponent(".ollama/models")
    var tags = [String: Set<String>]()
    var refs = 0
    for host in children(ollama.appendingPathComponent("manifests"), &output) {
      for owner in children(host, &output) {
        for model in children(owner, &output) {
          for tag in children(model, &output) {
            try Task.checkCancellation()
            guard let raw = readMetadata(tag),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: raw)
            else {
              output.skipped += 1
              continue
            }
            for layer in manifest.layers
            where layer.mediaType == "application/vnd.ollama.image.model" {
              guard layer.digest.wholeMatch(of: #/sha256:[0-9a-f]{64}/#) != nil else {
                output.skipped += 1
                continue
              }
              if refs >= maxDiscovered || (tags.count == maxRows && tags[layer.digest] == nil) {
                output.limited = true
                break
              }
              refs += 1
              tags[layer.digest, default: []].insert(
                model.lastPathComponent + ":" + tag.lastPathComponent)
            }
          }
        }
      }
    }
    for (digest, names) in tags {
      try Task.checkCancellation()
      let label = (names.min() ?? "Ollama") + (names.count > 1 ? " · \(names.count) tags" : "")
      record(
        ollama.appendingPathComponent("blobs/sha256-" + digest.dropFirst(7)), name: label,
        provider: .ollama)
    }
    for repo in children(base.appendingPathComponent(".cache/huggingface/hub"), &output)
    where repo.lastPathComponent.hasPrefix("models--") {
      for blob in children(repo.appendingPathComponent("blobs"), &output)
      where blob.lastPathComponent.wholeMatch(of: #/[0-9a-f]{64}/#) != nil {
        try Task.checkCancellation()
        let label = repo.lastPathComponent.dropFirst(8).replacingOccurrences(of: "--", with: "/")
        record(blob, name: label + " · " + blob.lastPathComponent.prefix(8), provider: .hub)
      }
    }
    for root in [".lmstudio/models", ".cache/lm-studio/models"] {
      for author in children(base.appendingPathComponent(root), &output) {
        for repo in children(author, &output) {
          for file in children(repo, &output)
          where ["gguf", "safetensors"].contains(file.pathExtension.lowercased()) {
            try Task.checkCancellation()
            record(file, name: file.lastPathComponent, provider: .studio)
          }
        }
      }
    }
    try match(&output, full: false)
  }

  // Only equal-length files need samples. Only candidates requested by the user get full reads.
  private static func fingerprint(_ item: Entry, full: Bool) throws -> SHA256.Digest? {
    guard let info = metadata(item.url, kind: S_IFREG), identity(info) == item.identity else {
      return nil
    }
    let fd = open(item.id, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: fd)
    defer { try? file.close() }
    var before = stat()
    guard fstat(fd, &before) == 0, identity(before) == item.identity else { return nil }
    var hash = SHA256()
    if full || item.bytes <= Int64(sampleLength * 3) {
      var remaining = item.bytes
      while remaining > 0 {
        try Task.checkCancellation()
        let count = autoreleasepool { () -> Int in
          guard let data = try? file.read(upToCount: Int(min(remaining, 262_144))) else { return 0 }
          hash.update(data: data)
          return data.count
        }
        guard count > 0 else { return nil }
        remaining -= Int64(count)
      }
    } else {
      let end = UInt64(item.bytes) - UInt64(sampleLength)
      for offset in [0, end / 2, end] {
        do { try file.seek(toOffset: offset) } catch { return nil }
        guard let data = try? file.read(upToCount: sampleLength), data.count == sampleLength else {
          return nil
        }
        hash.update(data: data)
      }
    }
    var after = stat()
    guard fstat(fd, &after) == 0, identity(after) == item.identity,
      let final = metadata(item.url, kind: S_IFREG), identity(final) == item.identity
    else { return nil }
    return hash.finalize()
  }

  static func match(_ result: inout Result, full: Bool) throws {
    result.checkedInFull = full
    let indices = result.entries.indices.filter { !full || result.entries[$0].group != nil }
    let buckets = Dictionary(grouping: indices) { result.entries[$0].bytes }
    var number = 0
    for size in buckets.keys.sorted(by: >) {
      guard let group = buckets[size], group.count > 1 else { continue }
      var samples = [SHA256.Digest: [Int]]()
      for index in group {
        try Task.checkCancellation()
        let item = result.entries[index]
        result.entries[index].group = nil
        result.entries[index].verified = false
        guard let hash = try fingerprint(item, full: full) else {
          result.entries[index].complete = false
          result.skipped += 1
          continue
        }
        samples[hash, default: []].append(index)
      }
      for indices in samples.values.filter({ $0.count > 1 }).sorted(by: { $0[0] < $1[0] }) {
        number += 1
        for i in indices {
          result.entries[i].group = number
          result.entries[i].verified = full
        }
      }
    }
  }
}

struct EnvironmentManager: View {
  typealias Inventory = EnvironmentInventory
  @EnvironmentObject var model: Model
  @State private var scope = Inventory.Scope.runtimes
  @State private var cache: [Inventory.Scope: Inventory.Result] = [:]
  @State private var request: UUID?
  @State private var verifying = false
  @State private var query = ""
  @State private var older = false
  @State private var matchesOnly = false
  @State private var detail: Inventory.Entry?
  @State private var error = ""

  private var current: Inventory.Result? { cache[scope] }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Picker("Inventory", selection: $scope) {
          ForEach(Inventory.Scope.allCases, id: \.self) { Text($0.rawValue) }
        }.labelsHidden().pickerStyle(.segmented).fixedSize()
        Spacer()
        if request != nil {
          Button("Cancel") { request = nil }.buttonStyle(.bordered).keyboardShortcut(.cancelAction)
        } else {
          Button(current == nil ? "Check" : "Refresh") {
            verifying = false
            request = UUID()
          }.buttonStyle(ActionStyle()).keyboardShortcut("r", modifiers: .command)
        }
      }
      Text(scope.note).foregroundStyle(Color.muted).fixedSize(horizontal: false, vertical: true)
      if request != nil {
        WorkflowState(
          symbol: "terminal", title: verifying ? "Verifying matches…" : "Checking installations…",
          detail: verifying
            ? "Reading possible matches in full, one file at a time."
            : "Checking local files on this Mac.", loading: true
        ).panel()
      } else if !error.isEmpty {
        WorkflowState(symbol: "exclamationmark.triangle", title: "Check interrupted", detail: error)
          .panel()
      } else if let result = current {
        inventory(result)
      } else {
        WorkflowState(
          symbol: scope == .models ? "cube" : "terminal",
          title: "Review \(scope.rawValue.lowercased())",
          detail: scope == .models
            ? "Only files of equal size are sampled. Verify possible matches before deciding what to keep."
            : "Check installation sizes and dates. Review project dependencies before making changes with the original tools."
        ).panel()
      }
    }
    .onChange(of: scope) {
      request = nil
      reset()
    }
    .onDisappear { request = nil }
    .task(id: request) {
      guard let token = request else { return }
      let selected = scope
      let pending = verifying ? current : nil
      let job = Task.detached(priority: .utility) { () throws -> Inventory.Result in
        if var pending {
          try Inventory.match(&pending, full: true)
          return pending
        }
        return try await Inventory.scan(selected)
      }
      do {
        let result = try await withTaskCancellationHandler {
          try await job.value
        } onCancel: {
          job.cancel()
        }
        guard !Task.isCancelled, request == token else { return }
        if pending == nil { reset() }
        if result.matching == 0 { matchesOnly = false }
        cache[selected] = result
      } catch {
        guard !Task.isCancelled, request == token else { return }
        self.error = error.localizedDescription
      }
      request = nil
    }
    .sheet(item: $detail) { item in
      VStack(alignment: .leading, spacing: 14) {
        Text(item.provider.rawValue).sectionTitle()
        Text(item.name).fontWeight(.medium).lineLimit(2)
        Text(shortPath(item.id)).font(.callout).foregroundStyle(Color.muted)
          .textSelection(.enabled).lineLimit(4).truncationMode(.middle)
        Text(item.provider.guide).fixedSize(horizontal: false, vertical: true)
        if let command = item.provider.inspection {
          HStack {
            Text(command).monospaced().textSelection(.enabled)
            Spacer()
            Button("Copy command") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(command, forType: .string)
            }.buttonStyle(.bordered)
          }.padding(12).background(Color.wash, in: RoundedRectangle(cornerRadius: 10))
        }
        HStack {
          RevealButton(url: item.url)
          if item.provider == .hub
            || (item.provider == .studio && item.url.pathExtension.lowercased() == "gguf")
          {
            Button("Review AI models") {
              detail = nil
              model.changeScope(1)
            }.buttonStyle(.bordered)
          }
          Spacer()
          Button("Done") { detail = nil }.buttonStyle(ActionStyle()).keyboardShortcut(
            .defaultAction)
        }
      }.padding(24).frame(width: 460).sheetSurface().onExitCommand { detail = nil }
    }
  }

  private func reset() {
    older = false
    matchesOnly = false
    query = ""
    error = ""
  }

  @ViewBuilder private func inventory(_ result: Inventory.Result) -> some View {
    let cutoff = Date(timeIntervalSinceNow: -180 * 86400)
    let rows = result.entries.filter { row in
      (!older || row.modified < cutoff) && (!matchesOnly || row.group != nil)
        && (query.isEmpty || row.name.localizedCaseInsensitiveContains(query)
          || row.provider.rawValue.localizedCaseInsensitiveContains(query)
          || row.id.localizedCaseInsensitiveContains(query))
    }
    HStack {
      Text("\(rows.count) shown").fontWeight(.medium)
      Spacer()
      Toggle("Over 180 days", isOn: $older).toggleStyle(.checkbox)
      SearchBox(prompt: "Search versions or paths", query: $query).frame(width: 195)
    }
    if scope == .models && result.matching == 0 && !result.entries.isEmpty {
      Text(
        result.checkedInFull ? "No matching files after verification." : "No likely copies found."
      )
      .foregroundStyle(Color.muted)
    } else if scope == .models && result.matching != 0 {
      HStack {
        Toggle("Matches only", isOn: $matchesOnly).toggleStyle(.checkbox)
        Spacer()
        if result.checkedInFull {
          Text("\(result.matching) files match by SHA-256").foregroundStyle(Color.sea)
        } else {
          Text("\(result.matching) possible matches").foregroundStyle(Color.muted)
          Button("Verify matches") {
            verifying = true
            request = UUID()
          }.buttonStyle(.bordered).help("Read all possible matches in full. This can take time.")
        }
      }
    }
    if rows.isEmpty {
      WorkflowState(
        symbol: "magnifyingglass",
        title: result.entries.isEmpty ? "No installations found" : "No matches",
        detail: result.entries.isEmpty
          ? "Only supported default locations are checked."
          : "Clear the search or adjust the filters."
      ).panel()
    } else {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(rows) { item in
            Button {
              detail = item
            } label: {
              HStack(spacing: 12) {
                Image(
                  systemName: scope == .models ? "cube" : scope == .devices ? "iphone" : "terminal"
                )
                .foregroundStyle(Color.sea).frame(width: 30, height: 30)
                .background(Color.selected, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                  Text(item.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                  Text(item.provider.rawValue).font(.callout).foregroundStyle(Color.muted)
                }
                Spacer()
                if let group = item.group {
                  Text((item.verified ? "Match " : "Group ") + String(group)).foregroundStyle(
                    Color.sea)
                }
                Text(item.modified.formatted(date: .abbreviated, time: .omitted))
                  .font(.caption).foregroundStyle(Color.muted)
                Text(size(item.bytes)).monospacedDigit().fontWeight(.medium)
                if !item.complete {
                  Text(scope == .models ? "Recheck" : "Partial").foregroundStyle(Color.caution)
                }
                Image(systemName: "chevron.right").foregroundStyle(Color.muted).font(.caption)
              }.padding(13).contentShape(Rectangle())
            }.buttonStyle(TileStyle()).help("Review " + shortPath(item.id))
            Divider()
          }
        }
      }.listSurface()
    }
    HStack {
      Text("Dates show modification. Sizes are logical and may include shared data.")
        .foregroundStyle(Color.muted)
      Spacer()
      if result.limited { Text("Limit reached").foregroundStyle(Color.caution) }
      if result.skipped > 0 { Text("\(result.skipped) skipped").foregroundStyle(Color.caution) }
    }.font(.caption)
  }
}
