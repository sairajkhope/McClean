import SwiftUI

extension Page {
  private var keywords: String {
    switch self {
    case .home: "dashboard storage summary"
    case .smart: "quick clean downloads installers"
    case .developer: "cargo target rust node_modules xcode docker models builds npm sdk environments python simulators ollama"
    case .history: "automation rules alerts snapshot growth disk compare changes"
    case .battery: "energy sleep wake charge power"
    case .privacy: "permissions extensions browsers cookies autofill sessions"
    case .cleanup: "logs caches deriveddata trash mail"
    case .large: "old downloads big files"
    case .duplicates: "identical copies similar photos images"
    case .apps: "applications remove leftovers orphaned"
    case .space: "disk folder sizes usage storage treemap"
    case .startup: "login launch agents daemons"
    case .cloud: "icloud synced downloads local"
    case .remote: "drive google dropbox onedrive rclone"
    case .malware: "antivirus monitor malware xprotect scan"
    case .updates: "software brew homebrew npm upgrade packages sparkle restore rollback"
    case .monitor: "cpu ram activity menu bar memory maintenance dns resource detective"
    }
  }

  static func tools(matching input: String) -> [Page] {
    let terms = ResultSearch.fold(input).split(whereSeparator: \.isWhitespace)
    let pages: [Page] = [.home, .smart] + allCases.filter { $0 != .home && $0 != .smart }
    var related = [Page]()
    let direct = pages.filter { page in
      let name = page.rawValue.lowercased()
      if terms.allSatisfy({ name.contains($0) }) { return true }
      if terms.allSatisfy({ name.contains($0) || page.keywords.contains($0) }) {
        related.append(page)
      }
      return false
    }
    return direct + related
  }
}

struct ToolSearch: View {
  @EnvironmentObject var model: Model
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var index = 0
  @FocusState private var focused: Bool

  private func open(_ page: Page) {
    dismiss()
    model.go(page)
  }

  var body: some View {
    let matches = Page.tools(matching: query)
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").foregroundStyle(Color.sea)
        TextField("Find a tool", text: $query).textFieldStyle(.plain)
          .font(.system(size: 17)).focused($focused)
          .onChange(of: query) { index = 0 }
          .onKeyPress(.upArrow) {
            index = max(0, index - 1)
            return .handled
          }
          .onKeyPress(.downArrow) {
            index = min(max(0, matches.count - 1), index + 1)
            return .handled
          }
          .onSubmit {
            if matches.indices.contains(index) { open(matches[index]) }
          }
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
      }.padding(.horizontal, 6)
      if matches.isEmpty {
        WorkflowState(
          symbol: "magnifyingglass", title: "No matching tools",
          detail: "Try a name like Storage or a task like updates.")
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            VStack(spacing: 2) {
              ForEach(Array(matches.enumerated()), id: \.element) { i, page in
                Button {
                  open(page)
                } label: {
                  HStack(spacing: 12) {
                    Image(systemName: page.symbol).foregroundStyle(Color.sea).frame(width: 20)
                    Text(page.rawValue).font(.system(size: 13, weight: .medium))
                    Spacer()
                    if i == index { Image(systemName: "return").foregroundStyle(Color.muted) }
                  }.padding(.horizontal, 12).frame(height: 36).contentShape(Rectangle())
                    .background(
                      i == index ? Color.selected : .clear,
                      in: RoundedRectangle(cornerRadius: 10))
                }.buttonStyle(TileStyle()).id(page)
                  .accessibilityAddTraits(i == index ? .isSelected : [])
              }
            }.padding(6)
          }.listSurface()
            .onChange(of: index) {
              if matches.indices.contains(index) { proxy.scrollTo(matches[index]) }
            }
            .onChange(of: query) {
              if let first = matches.first { proxy.scrollTo(first, anchor: .top) }
            }
        }
      }
    }.frame(width: 412, height: 350).padding(18).sheetSurface().onAppear { focused = true }
  }
}
