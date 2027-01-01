import SwiftUI

// Reports and filtered results preserve the scanner's descending byte order.
// Keep the view and layout cost independent of the size of the entire report.
enum StorageMap {
  static let limit = 24
  static func page(_ rows: [Item], from start: Int) -> ArraySlice<Item> {
    guard rows.indices.contains(start) else { return [] }
    // Separate orders of magnitude instead of drawing sub-pixel buttons.
    let floor = max(1, rows[start].bytes / 64)
    return rows[start...].prefix(limit).prefix(while: { $0.bytes >= floor })
  }

  // Squarify adjacent items along the shorter side until adding one more
  // would make the least square rectangle in the strip even longer.
  static func layout(_ rows: ArraySlice<Item>, in size: CGSize) -> [CGRect] {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0, !rows.isEmpty
    else { return [] }
    let weights = rows.map { CGFloat($0.bytes) }
    guard weights.allSatisfy({ $0 > 0 }) else { return [] }
    var remaining = weights.reduce(0, +)
    var bounds = CGRect(origin: .zero, size: size)
    var frames = [CGRect]()
    frames.reserveCapacity(rows.count)
    while frames.count < weights.count {
      let vertical = bounds.width >= bounds.height
      let side = min(bounds.width, bounds.height)
      let scale = bounds.width * bounds.height / remaining
      let start = frames.count
      var end = start
      var sum: CGFloat = 0
      var worst = CGFloat.infinity
      while end < weights.count {
        let next = sum + weights[end]
        let ratio = scale * next * next / (side * side)
        let score = max(weights[start] / ratio, ratio / weights[end])
        if score > worst { break }
        worst = score
        sum = next
        end += 1
      }
      let fraction = end == weights.count ? 1 : min(1, sum / remaining)
      let span = (vertical ? bounds.width : bounds.height) * fraction
      let (strip, rest) = bounds.divided(atDistance: span, from: vertical ? .minXEdge : .minYEdge)
      var available = strip
      for i in start..<end {
        let (tile, tail) = available.divided(
          atDistance: side * weights[i] / sum, from: vertical ? .minYEdge : .minXEdge)
        frames.append(i == end - 1 ? available : tile)
        available = tail
      }
      remaining -= sum
      bounds = rest
    }
    return frames
  }

  static func canExplore(_ item: Item) -> Bool {
    item.directory && (item.path as NSString).pathExtension.lowercased() != "app"
  }

  // Avoid sending protected locations such as the home Library to a known
  // unsupported scan. The scanner still validates the actual path on launch.
  static func canFindLargeFiles(_ item: Item) -> Bool {
    guard canExplore(item) else { return false }
    let root = (item.path as NSString).pathComponents
    let library = (home.appendingPathComponent("Library").path as NSString).pathComponents
    guard root.count > 1, !root.starts(with: library) else { return false }
    switch root[1] {
    case "System", "Applications", "Library", "bin", "dev", "opt", "sbin", "usr":
      return false
    case "private":
      if root.starts(with: ["/", "private", "etc"])
        || root.starts(with: ["/", "private", "var", "db"])
      {
        return false
      }
    default: break
    }
    return !root.contains {
      ["app", "framework", "photoslibrary", "bundle"].contains(
        ($0 as NSString).pathExtension.lowercased())
    }
  }

  // A map is a size estimate. Transfer only the location to the regular
  // scanner. No Storage item, selection, or cleanup permission crosses over.
  @MainActor static func findLargeFiles(_ item: Item, in model: Model) {
    guard model.page == .space, !model.scanning, !model.working, !model.confirm,
      item.kind == "Storage", canFindLargeFiles(item),
      item.url.deletingLastPathComponent().path == model.folder.path
    else { return }
    guard item.unchanged else {
      model.notice = Notice(
        title: "Folder changed", body: "Rescan Space Explorer to refresh this folder.")
      return
    }
    model.go(.large)
    model.folder = item.url
    model.scan()
  }
}

struct StorageTreemap: View {
  @EnvironmentObject private var model: Model
  let rows: [Item]
  private let showList: (() -> Void)?
  @State private var inspected: String?
  @State private var trail = [Int]()

  init(rows: [Item], showList: (() -> Void)? = nil) {
    self.rows = rows
    self.showList = showList
  }

  private func reset() {
    inspected = nil
    trail = []
  }

  var body: some View {
    let current = StorageMap.page(rows, from: trail.last ?? 0)
    VStack(spacing: 8) {
      if current.isEmpty {
        WorkflowState(
          symbol: "square.grid.2x2", title: "No measurable sizes",
          detail: "Switch to List to see empty items and incomplete results.")
        if let showList { Button("Show list", action: showList).buttonStyle(.bordered) }
      } else {
        let visibleBytes = current.reduce(Int64(0)) { $0 + $1.bytes }
        if rows.count > current.count { pager(current, bytes: visibleBytes) }
        GeometryReader { proxy in
          let frames = StorageMap.layout(current, in: proxy.size)
          ZStack(alignment: .topLeading) {
            ForEach(Array(frames.enumerated()), id: \.offset) { offset, rect in
              let item = current[current.startIndex + offset]
              MapTile(
                item: item, rank: offset, area: rect.size,
                selected: inspected == item.path,
                fraction: Double(item.bytes) / Double(visibleBytes)
              ) {
                inspected = item.path
              }
              .contextMenu {
                if StorageMap.canExplore(item) {
                  Button("Explore folder") { model.explore(item.url) }
                }
                if StorageMap.canFindLargeFiles(item) {
                  Button("Find large files") { StorageMap.findLargeFiles(item, in: model) }
                }
                Button("Reveal in Finder") {
                  NSWorkspace.shared.activateFileViewerSelecting([item.url])
                }
              }
              .position(x: rect.midX, y: rect.midY)
            }
          }
        }
        if let item = current.first(where: { $0.path == inspected }) {
          inspector(item)
        } else {
          Label(
            "Select a tile to inspect it. Larger tiles use more space.", systemImage: "cursorarrow"
          )
          .foregroundStyle(Color.muted).font(.system(size: 12.5))
          .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading).padding(.horizontal, 8)
        }
      }
    }.padding(10).listSurface()
      .onChange(of: model.query) { reset() }
      .onChange(of: model.folder) { reset() }
      .onChange(of: rows.count) { reset() }
  }

  private func pager(_ current: ArraySlice<Item>, bytes: Int64) -> some View {
    let hasNext = current.endIndex < rows.count && rows[current.endIndex].bytes > 0
    return HStack(spacing: 9) {
      Text(
        "Items \(current.startIndex + 1)–\(current.endIndex) of \(rows.count) · \(size(bytes)) mapped"
      )
      .monospacedDigit().foregroundStyle(Color.muted)
      Spacer()
      if let showList {
        Button("Show list", action: showList).foregroundStyle(Color.sea)
      }
      if !trail.isEmpty || hasNext {
        Button {
          inspected = nil
          _ = trail.popLast()
        } label: {
          Image(systemName: "chevron.left").frame(width: 26, height: 24)
        }
        .disabled(trail.isEmpty).opacity(trail.isEmpty ? 0.4 : 1).accessibilityLabel(
          "Map larger items"
        ).help("Map larger items")
        Button {
          inspected = nil
          trail.append(current.endIndex)
        } label: {
          Image(systemName: "chevron.right").frame(width: 26, height: 24)
        }
        .disabled(!hasNext).opacity(hasNext ? 1 : 0.4).accessibilityLabel("Map smaller items").help(
          "Map smaller items")
      }
    }.font(.system(size: 12, weight: .medium)).buttonStyle(TileStyle()).padding(.horizontal, 6)
  }

  private func inspector(_ item: Item) -> some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        Text(shortPath(item.path)).font(.system(size: 13, weight: .medium))
          .lineLimit(1).truncationMode(.middle).help(item.path)
        Text(size(item.bytes) + (item.complete ? "" : " · Partial size"))
          .foregroundStyle(item.complete ? Color.muted : Color.caution)
          .font(.system(size: 12)).monospacedDigit()
      }
      Spacer(minLength: 0)
      RevealButton(url: item.url)
      if StorageMap.canFindLargeFiles(item) {
        Button("Find large files") { StorageMap.findLargeFiles(item, in: model) }
          .buttonStyle(.bordered)
          .help("Run a fresh Large Files scan in this folder. Nothing will be selected.")
      }
      if StorageMap.canExplore(item) {
        Button("Explore") { model.explore(item.url) }.buttonStyle(ActionStyle())
      }
    }.frame(height: 42).padding(.horizontal, 6)
  }
}

private struct MapTile: View {
  let item: Item
  let rank: Int
  let area: CGSize
  let selected: Bool
  let fraction: Double
  let inspect: () -> Void
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovered = false
  @FocusState private var focused: Bool

  private var fill: Color {
    switch rank {
    case 0: .ink
    case 1: .citron
    default: [Color.selected, .wash, .divider][(rank - 2) % 3]
    }
  }

  var body: some View {
    let name = (item.path as NSString).lastPathComponent
    let roomy = area.width >= 135 && area.height >= 102
    let compact = area.width <= 54 || area.height < 33
    let shape = RoundedRectangle(cornerRadius: roomy ? 12 : 8)
    let percent = fraction.formatted(.percent.precision(.fractionLength(0...1)))
    Button(action: inspect) {
      VStack(alignment: .leading, spacing: roomy ? 5 : 3) {
        if roomy {
          HStack {
            Image(systemName: item.directory ? "folder.fill" : "doc.fill")
            Spacer()
            Text(percent).monospacedDigit()
          }.font(.system(size: 12, weight: .medium))
            .foregroundStyle(rank == 0 ? Color.citron : Color.sea)
          Spacer(minLength: 2)
        }
        if compact && min(area.width, area.height) >= 22 {
          Image(systemName: item.directory ? "folder.fill" : "doc.fill")
            .font(.system(size: 11)).foregroundStyle(rank == 0 ? Color.citron : Color.sea)
            .frame(maxWidth: .infinity)
        }
        if !compact {
          Text(verbatim: name).font(.system(size: roomy ? 15 : 12, weight: .semibold))
            .truncationMode(.middle)
        }
        if area.width >= 64 && area.height >= 54 {
          Text(size(item.bytes)).font(.system(size: roomy ? 19 : 11.5, weight: .medium))
            .monospacedDigit()
        }
      }.lineLimit(1)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(roomy ? 14 : compact ? 2 : 7)
        .foregroundStyle(rank == 0 ? .white : Color.ink)
        .frame(width: max(0, area.width - 4), height: max(0, area.height - 4))
        .background(fill, in: shape)
        .clipShape(shape)
        .overlay(
          shape.strokeBorder(
            rank == 0 ? Color.citron : Color.sea,
            lineWidth: selected || focused ? 3 : hovered ? 1.5 : 0)
        )
        .contentShape(shape)
    }.buttonStyle(.plain)
      .focused($focused).onHover { hovered = $0 }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
      .help("\(item.path) · \(size(item.bytes))" + (item.complete ? "" : " · Partial size"))
      .accessibilityLabel(name + (item.directory ? ", folder" : ", file"))
      .accessibilityValue(
        "\(size(item.bytes)), \(percent) of mapped items" + (item.complete ? "" : ", partial")
      )
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}
