import SwiftUI

enum Cloud {
  static let iCloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
  static let providers = home.appendingPathComponent("Library/CloudStorage")
  static var roots: [URL] {
    let folders =
      (try? FileManager.default.contentsOfDirectory(
        at: providers, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles))
      ?? []
    return ([iCloud] + folders).filter {
      (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
  }
  static func inside(_ path: String, _ root: URL) -> Bool {
    path == root.path || path.hasPrefix(root.path + "/")
  }
  static func eligible(_ url: URL) throws -> Bool {
    guard inside(url.path, iCloud), FileManager.default.isUbiquitousItem(at: url) else {
      return false
    }
    let info = try url.resourceValues(forKeys: [
      .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
      .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey,
    ])
    return info.ubiquitousItemIsUploaded == true && info.ubiquitousItemIsUploading == false
      && info.ubiquitousItemHasUnresolvedConflicts == false
      && info.ubiquitousItemDownloadingStatus == .current
  }
  static func evict(
    _ targets: [Item], eligible: (URL) throws -> Bool = eligible,
    evict: (URL) throws -> Void = { try FileManager.default.evictUbiquitousItem(at: $0) }
  ) throws -> [String] {
    try Model.verify(targets)
    var skipped = [String]()
    for file in targets {
      do {
        guard file.kind == "Downloaded", !file.directory, try eligible(file.url), file.unchanged
        else { throw ScanError("Not synced") }
        try evict(file.url)
      } catch { skipped.append(file.path) }
    }
    return skipped
  }
}

struct CloudOptions: View {
  @EnvironmentObject var model: Model
  @State private var refresh = UUID()
  var roots: [URL] { model.drives }
  var body: some View {
    VStack(alignment: .leading, spacing: 11) {
      HStack {
        if !roots.isEmpty {
          Picker(
            "Drive",
            selection: Binding<URL>(
              get: { roots.first { Cloud.inside(model.folder.path, $0) } ?? model.folder },
              set: { url in
                model.clear()
                model.folder = url
                model.localOnly = url == Cloud.iCloud
              })
          ) {
            ForEach(roots, id: \.self) { url in
              Text(url == Cloud.iCloud ? "iCloud Drive" : url.lastPathComponent).tag(url)
            }
          }.frame(maxWidth: 240)
        }
        if roots.isEmpty { Text("Synced drives").fontWeight(.medium) }
        Button {
          refresh = UUID()
        } label: {
          Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
        }.buttonStyle(TileStyle()).help("Refresh drives").accessibilityLabel("Refresh drives")
        Spacer()
        Picker("Find", selection: $model.cloudMode) {
          Text("All files").tag(0)
          Text("50 MB or more").tag(1)
          Text("Local duplicates").tag(2)
        }.disabled(roots.isEmpty).pickerStyle(.segmented).labelsHidden().frame(width: 360).onChange(
          of: model.cloudMode
        ) {
          _, _ in model.clear()
        }
      }
      if !roots.isEmpty && Cloud.inside(model.folder.path, Cloud.iCloud) {
        Toggle("Remove downloads only · keep files in iCloud", isOn: $model.localOnly).toggleStyle(
          .switch
        ).onChange(of: model.localOnly) { _, _ in model.resetSelection() }
      }
      if !roots.isEmpty && !model.localOnly {
        Label(
          "Moving synced files to Trash can delete them on every device.",
          systemImage: "exclamationmark.triangle.fill"
        ).foregroundStyle(Color.caution)
      }
    }.padding(15).panel().disabled(model.scanning || model.loadingDrives).task(id: refresh) {
      model.loadingDrives = true
      let found = await Task.detached(priority: .utility) { Cloud.roots }.value
      guard !Task.isCancelled, model.page == .cloud else { return }
      model.loadingDrives = false
      model.drives = found
      if !found.contains(where: { Cloud.inside(model.folder.path, $0) }) {
        model.clear()
        model.folder = found.first ?? Cloud.iCloud
        model.localOnly = model.folder == Cloud.iCloud
      }
    }
  }
}
