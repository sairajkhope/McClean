import SwiftUI

struct RemoteSearchView: View {
  let account: RemoteAccount
  let base: [String]
  let openFolder: ([String]) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var result: RemoteInventory.Result?
  @State private var request: RemoteLookup?
  @State private var message = ""
  @State private var duplicates = false
  @State private var query = ""

  private func stop() {
    request?.cancel()
    request = nil
  }

  private func search() {
    guard request == nil else { return }
    let lookup = RemoteLookup()
    request = lookup
    message = ""
    let duplicates = self.duplicates
    let task = Task.detached(priority: .utility) { [account, base] in
      try lookup.scan(account: account, base: base, duplicates: duplicates)
    }
    Task {
      do {
        let inventory = try await task.value
        guard request === lookup else { return }
        result = inventory
      } catch {
        guard request === lookup else { return }
        message = error.localizedDescription
      }
      request = nil
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Text("Search Subfolders").sectionTitle()
        Spacer()
        Button("Done") {
          stop()
          dismiss()
        }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
      }
      Text(account.provider.rawValue + " · " + account.label + " · /" + base.joined(separator: "/"))
        .lineLimit(1).truncationMode(.middle).foregroundStyle(Color.muted)
      HStack {
        Picker("Search mode", selection: $duplicates) {
          Text("All files").tag(false)
          Text("Duplicate candidates").tag(true)
        }.pickerStyle(.segmented).labelsHidden().fixedSize()
          .disabled(request != nil).onChange(of: duplicates) {
            result = nil
            message = ""
            query = ""
          }
        Spacer()
        if request != nil {
          Button("Stop") { stop() }.buttonStyle(.bordered)
        } else {
          Button(result == nil ? "Scan" : "Rescan", action: search).buttonStyle(ActionStyle())
        }
      }
      if !message.isEmpty {
        Text(message).foregroundStyle(Color.caution).fixedSize(horizontal: false, vertical: true)
      }
      if request != nil {
        WorkflowState(
          symbol: "icloud", title: "Reading file metadata…",
          detail: "Keep this sheet open. Stop at any time.", loading: true
        ).panel()
      } else if let result {
        results(result)
      } else {
        WorkflowState(
          symbol: duplicates ? "square.on.square" : "folder",
          title: duplicates ? "Compare provider checksums" : "Search by relative path",
          detail: duplicates
            ? "Requires matching size and SHA-256 or Dropbox content hashes. OneDrive usually provides only QuickXor, which is skipped."
            : "Scan once, then filter by file or folder name without another network request."
        ).panel()
      }
      Text("Read-only scan · Up to 12 levels and 10,000 files. No file contents are downloaded.")
        .font(.system(size: 12)).foregroundStyle(Color.muted)
    }.padding(22).frame(width: 620, height: 495).sheetSurface().onDisappear { stop() }
  }

  @ViewBuilder private func results(_ report: RemoteInventory.Result) -> some View {
    let matching =
      query.isEmpty
      ? report.hits
      : report.hits.filter {
        $0.path.localizedCaseInsensitiveContains(query)
      }
    let groups = duplicates && !query.isEmpty ? Set(matching.compactMap(\.group)) : []
    let shown = groups.isEmpty ? matching : report.hits.filter { groups.contains($0.group ?? -1) }
    HStack {
      SearchBox(prompt: "Filter paths", query: $query).frame(width: 200)
      Spacer()
      Text("\(shown.count) shown · \(report.scanned) listed · \(report.skipped) skipped")
        .foregroundStyle(Color.muted).monospacedDigit().font(.system(size: 12))
    }
    if shown.isEmpty {
      WorkflowState(
        symbol: "magnifyingglass",
        title: !query.isEmpty
          ? "No matching paths" : duplicates ? "No matching checksums" : "No files found",
        detail: !query.isEmpty
          ? "Try another word or clear the filter."
          : duplicates && report.skipped > 0
            ? "Files without supported hashes or distinct IDs could not be compared."
            : "Open another folder or change the search mode."
      ).panel()
    } else {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(shown) { hit in
            Button {
              openFolder(base + hit.parent)
            } label: {
              HStack(spacing: 10) {
                if let group = hit.group {
                  Text("Group \(group)").font(.caption).foregroundStyle(Color.sea)
                }
                Text(hit.path).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(hit.size < 0 ? "Unknown" : size(hit.size)).foregroundStyle(Color.muted)
                Image(systemName: "folder").foregroundStyle(Color.sea)
              }.padding(12).contentShape(Rectangle())
            }.buttonStyle(TileStyle()).help("Open containing folder · " + hit.path)
            Divider()
          }
        }
      }.listSurface()
      Text(
        duplicates
          ? "Candidates only. Select a path to review its containing folder."
          : "Select a path to open its containing folder."
      )
      .font(.callout).foregroundStyle(Color.sea)
    }
  }
}
