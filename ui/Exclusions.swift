import SwiftUI

// Store each rule separately so removing a parent never forgets a child rule.
// Only outermost paths are needed for lookup. Slash boundaries keep Project
// and Project-old independent, even when the candidate is the parent.
struct CleanupExclusions {
  static let preference = "cleanupExcludedPaths"
  let paths: [String]
  private let roots: [String]

  init(_ entries: [String]) {
    var seen = Set<String>()
    paths = entries.filter { $0.hasPrefix("/") && seen.insert(Self.key($0)).inserted }
    var outer = [String]()
    for key in seen.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
      if let previous = outer.last, key.utf8.starts(with: previous.utf8) { continue }
      outer.append(key)
    }
    roots = outer
  }

  private static func key(_ path: String) -> String {
    let folded = path.utf8.allSatisfy { $0 < 128 }
      ? path.lowercased()
      : path.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    return folded.utf8.last == 47 ? folded : folded + "/"
  }

  func blocks(_ path: String) -> Bool {
    guard !roots.isEmpty else { return false }
    let candidate = Self.key(path).utf8
    // A matching child is at the insertion point. A parent can only be the
    // preceding entry because the sorted lookup roots have no overlap.
    var lo = 0
    var hi = roots.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if roots[mid].utf8.lexicographicallyPrecedes(candidate) {
        lo = mid + 1
      } else {
        hi = mid
      }
    }
    return (lo < roots.count && roots[lo].utf8.starts(with: candidate))
      || (lo > 0 && candidate.starts(with: roots[lo - 1].utf8))
  }
}

struct ExclusionButton: View {
  @EnvironmentObject var model: Model
  var body: some View {
    let count = model.exclusions.paths.count
    Button {
      model.showExclusions = true
    } label: {
      Label(count == 0 ? "Exclusions" : "Exclusions (\(count))", systemImage: "lock")
    }.buttonStyle(.bordered).disabled(model.scanning || model.working || model.confirm)
      .help("Manage paths excluded from cleanup")
      .sheet(isPresented: $model.showExclusions) {
        ExclusionSheet().environmentObject(model)
      }
  }
}

private struct ExclusionSheet: View {
  @EnvironmentObject var model: Model

  private func choose() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.prompt = "Exclude"
    panel.message = "Choose files, folders or apps to keep out of cleanup."
    guard panel.runModal() == .OK else { return }
    // Retain the exact selection if a provider cannot resolve an offline item.
    model.exclude(panel.urls.map { Background.physicalPath($0) ?? $0.path })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Cleanup exclusions").sectionTitle()
      Text("Excluded paths stay visible in scans. Items inside them and folders containing them are locked for Trash and iCloud download removal.")
        .fixedSize(horizontal: false, vertical: true)
      if model.exclusions.paths.isEmpty {
        WorkflowState(symbol: "lock", title: "No exclusions",
          detail: "Add a file, folder or app here, or right-click a scan result.")
          .listSurface()
      } else {
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(model.exclusions.paths, id: \.self) { path in
              HStack(spacing: 10) {
                Image(systemName: "lock.fill").foregroundStyle(Color.sea)
                Text(shortPath(path)).lineLimit(1).truncationMode(.middle)
                  .help(path).textSelection(.enabled)
                Spacer()
                Button("Remove Exclusion") { model.removeExclusion(path) }
                  .buttonStyle(.bordered).accessibilityLabel("Remove exclusion for " + path)
              }.padding(12)
              Divider()
            }
          }
        }.listSurface()
      }
      Text("Paths are saved on this Mac. Update the list after moving or renaming an item. Exclusions don’t apply to Cloud Accounts, Docker or app updates.")
        .font(.system(size: 12)).foregroundStyle(Color.muted)
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("Add Paths…", action: choose).buttonStyle(.bordered)
        Spacer()
        Button("Done") { model.showExclusions = false }
          .buttonStyle(ActionStyle()).keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 540, height: 410).sheetSurface()
      .disabled(model.working || model.confirm)
      .onExitCommand { model.showExclusions = false }
  }
}
