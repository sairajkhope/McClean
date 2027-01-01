import SwiftUI

// Shared controls use the same surfaces, typography and interaction styles as Overview.
extension Color {
  static let caution = Color(0xa44018)
  static let destructive = Color(0xb43838)
}

extension View {
  func sheetSurface() -> some View {
    foregroundStyle(Color.ink).background(Color.paper).tint(.sea).preferredColorScheme(.light)
  }
  func listSurface() -> some View {
    clipShape(RoundedRectangle(cornerRadius: 16)).panel()
  }
}

struct SearchBox: View {
  let prompt: String
  @Binding var query: String
  @FocusState private var focused: Bool
  var body: some View {
    HStack(spacing: 6) {
      Button { focused = true } label: {
        Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
      }.buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
        .help("Find (⌘F)").accessibilityLabel("Focus search")
      TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
      if !query.isEmpty {
        Button {
          query = ""
          focused = true
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
        }.buttonStyle(.plain).accessibilityLabel("Clear search").help("Clear search")
      }
    }.font(.system(size: 12.5)).padding(.horizontal, 10).frame(height: 32)
      .background(Color.wash, in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(focused ? Color.sea : .clear))
      .onTapGesture { focused = true }
  }
}

struct WorkflowState: View {
  let symbol: String
  let title: String
  let detail: String
  var loading = false
  var body: some View {
    VStack(spacing: 10) {
      ZStack {
        RoundedRectangle(cornerRadius: 14).fill(Color.selected)
        if loading {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: symbol).font(.system(size: 21, weight: .medium))
            .foregroundStyle(Color.sea).accessibilityHidden(true)
        }
      }.frame(width: 48, height: 48)
      Text(title).sectionTitle()
      if !detail.isEmpty {
        Text(detail).font(.system(size: 12.5)).lineSpacing(3)
          .foregroundStyle(Color.muted).frame(maxWidth: 390)
      }
    }.multilineTextAlignment(.center).padding(16)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

struct RevealButton: View {
  let url: URL
  var body: some View {
    Button {
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } label: {
      Image(systemName: "magnifyingglass").frame(width: 26, height: 26)
        .foregroundStyle(Color.sea).contentShape(Rectangle())
    }.buttonStyle(TileStyle()).help("Reveal in Finder")
      .accessibilityLabel("Reveal \(url.lastPathComponent) in Finder")
  }
}
