import Accelerate
import Darwin
import ImageIO
import SwiftUI

// The Rust walk supplies verified paths and the same metadata tokens as other
// local scans. Pass an open file to ImageIO so decoding never reopens a path.
private final class PhotoReader {
  let fd: Int32

  init?(_ item: Item) {
    var attributes = stat()
    guard item.complete, !item.directory, item.bytes > 0, item.bytes <= 64 * 1024 * 1024,
      lstat(item.path, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG,
      attributes.st_nlink == 1, attributes.st_flags & 0x4000_0000 == 0, item.unchanged
    else { return nil }
    fd = open(item.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return nil }
  }

  deinit { if fd >= 0 { close(fd) } }

  func matches(_ item: Item) -> Bool {
    var m = stat()
    guard fstat(fd, &m) == 0, m.st_mode & S_IFMT == S_IFREG, m.st_flags & 0x4000_0000 == 0,
      m.st_nlink == 1, m.st_size == item.bytes
    else { return false }
    return item.identity
      == "\(UInt32(bitPattern: m.st_dev))-\(m.st_ino)-\(m.st_ctimespec.tv_sec)-\(m.st_ctimespec.tv_nsec)"
  }

  static func thumbnail(_ item: Item, pixels: Int) -> CGImage? {
    guard let reader = PhotoReader(item), reader.matches(item) else { return nil }
    var callbacks = CGDataProviderDirectCallbacks(
      version: 0, getBytePointer: nil, releaseBytePointer: nil,
      getBytesAtPosition: { info, buffer, offset, count in
        guard let info, !Task.isCancelled else { return 0 }
        let file = Unmanaged<PhotoReader>.fromOpaque(info).takeUnretainedValue()
        return max(0, pread(file.fd, buffer, count, offset))
      },
      releaseInfo: { info in
        if let info { Unmanaged<PhotoReader>.fromOpaque(info).release() }
      })
    let retained = Unmanaged.passRetained(reader)
    guard
      let provider = CGDataProvider(
        directInfo: retained.toOpaque(), size: item.bytes, callbacks: &callbacks)
    else {
      retained.release()
      return nil
    }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithDataProvider(provider, options),
      let type = CGImageSourceGetType(source) as String?,
      ["public.png", "public.jpeg", "public.heic", "public.heif"].contains(type),
      CGImageSourceGetCount(source) == 1,
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
      let w = info[kCGImagePropertyPixelWidth] as? Int,
      let h = info[kCGImagePropertyPixelHeight] as? Int,
      (24...32768).contains(w), (24...32768).contains(h),
      w * h <= (type == "public.png" ? 14_000_000 : 64_000_000)
    else { return nil }
    let downsample =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, downsample),
      !Task.isCancelled, reader.matches(item), item.unchanged
    else { return nil }
    return image
  }
}

private struct PhotoSignature {
  let aspect: Float
  let color: SIMD3<Float>
  let light: [Float]
  let bits: UInt64

  init?(_ image: CGImage) {
    guard
      let context = CGContext(
        data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let rect = CGRect(x: 0, y: 0, width: 8, height: 8)
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(rect)
    context.interpolationQuality = .high
    context.draw(image, in: rect)
    guard let data = context.data else { return nil }
    defer { withExtendedLifetime(context) {} }
    let bytes = data.assumingMemoryBound(to: UInt8.self)
    var rgb = SIMD3<Float>.zero
    var luma = [Float]()
    luma.reserveCapacity(64)
    for i in stride(from: 0, to: 256, by: 4) {
      let c = SIMD3(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2]))
      rgb += c
      luma.append(0.299 * c.x + 0.587 * c.y + 0.114 * c.z)
    }
    let centered = vDSP.add(-vDSP.mean(luma), luma)
    // Nearly blank images have unstable hashes and are easy to confuse.
    guard vDSP.rootMeanSquare(centered) >= 5 else { return nil }
    aspect = Float(image.width) / Float(image.height)
    color = rgb / 64
    light = centered
    bits = centered.reduce(UInt64(0)) { ($0 << 1) | ($1 >= 0 ? 1 : 0) }
  }

  func matches(_ other: Self) -> Bool {
    guard (bits ^ other.bits).nonzeroBitCount <= 7,
      abs(aspect - other.aspect) <= 0.08 * min(aspect, other.aspect)
    else { return false }
    let d = color - other.color
    return d.x * d.x + d.y * d.y + d.z * d.z < 3 * 25 * 25
      && vDSP.distanceSquared(light, other.light) < 64 * 12 * 12
  }
}

struct PhotoGroup: Identifiable, Sendable {
  var items: [Item]
  var id: String { items[0].id }
}

struct PhotoReport: Sendable {
  var groups: [PhotoGroup]
  let compared, skipped: Int
  let limited: Bool

  static func scan(folder: URL, worker: Worker, progress: @Sendable (Int, Int) -> Void) throws
    -> Self
  {
    try Task.checkCancellation()
    guard
      !folder.pathComponents.contains(where: {
        let suffix = ($0 as NSString).pathExtension.lowercased()
        return suffix == "photoslibrary" || suffix == "photolibrary"
      })
    else { throw ScanError("Choose an exported folder outside the Photos library.") }
    let report = try worker.run(["photos", folder.path])
    let count = min(report.items.count, 10_000)
    var signatures = [PhotoSignature]()
    var groups = [PhotoGroup]()
    var buckets = [Int: [Int]]()
    var checked = [Int]()
    var compared = 0
    progress(0, count)
    for (index, item) in report.items.prefix(count).enumerated() {
      try Task.checkCancellation()
      if index > 0 && index.isMultiple(of: 16) { progress(index, count) }
      guard
        let sample = autoreleasepool(invoking: {
          PhotoReader.thumbnail(item, pixels: 96).flatMap(PhotoSignature.init)
        })
      else { continue }
      compared += 1
      // Two 64-bit hashes within seven bits always share an entire byte.
      // Index only group representatives to avoid chaining unrelated shots.
      func key(_ band: Int) -> Int {
        (band << 8) | Int((sample.bits >> (band * 8)) & 255)
      }
      var match: Int?
      search: for band in 0..<8 {
        for candidate in buckets[key(band)] ?? [] where checked[candidate] != index {
          checked[candidate] = index
          if sample.matches(signatures[candidate]) {
            match = candidate
            break search
          }
        }
      }
      if let match {
        groups[match].items.append(item)
      } else {
        for band in 0..<8 { buckets[key(band), default: []].append(groups.count) }
        groups.append(PhotoGroup(items: [item]))
        signatures.append(sample)
        checked.append(index)
      }
    }
    try Task.checkCancellation()
    groups.removeAll { $0.items.count < 2 }
    groups.sort {
      $0.items.count != $1.items.count ? $0.items.count > $1.items.count : $0.id < $1.id
    }
    return PhotoReport(
      groups: groups, compared: compared, skipped: report.skipped + count - compared,
      limited: report.items.count > count)
  }

  mutating func discard(_ paths: Set<String>) {
    for i in groups.indices { groups[i].items.removeAll { paths.contains($0.path) } }
    groups.removeAll { $0.items.count < 2 }
  }

  func move(
    _ paths: Set<String>, exclusions: CleanupExclusions,
    sendToTrash: (URL) throws -> Void
  ) throws -> [String] {
    var targets = [Item]()
    var keepers = [Item]()
    var keeperFor = [String: Item]()
    for group in groups {
      let selected = group.items.filter { paths.contains($0.id) }
      guard !selected.isEmpty else { continue }
      guard let keeper = group.items.first(where: { !paths.contains($0.id) }) else {
        throw ScanError("Keep at least one photo in each group.")
      }
      keepers.append(keeper)
      for item in selected { keeperFor[item.id] = keeper }
      targets += selected
    }
    guard !paths.isEmpty, targets.count == paths.count,
      !targets.contains(where: { exclusions.blocks($0.path) || $0.locked })
    else { throw ScanError("Some photos are unavailable or excluded. Check the selection.") }
    // Model.move verifies the original Rust tokens for the batch before moving
    // any files. Visual matches never use or impersonate SHA-256 groups.
    return try Model.move(targets, keeping: keepers) { url in
      guard let keeper = keeperFor[url.path], keeper.unchanged,
        Background.physicalPath(keeper.url) == keeper.path,
        Background.physicalPath(url) == url.path
      else { throw ScanError("The retained photo or a selected path changed.") }
      try sendToTrash(url)
    }
  }
}

// Decode only visible previews, serially, to avoid a burst of ImageIO work
// while scrolling through a big group. No thumbnail cache or files on disk.
private actor PhotoPreviews {
  static let shared = PhotoPreviews()
  func load(_ item: Item, pixels: Int) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    return autoreleasepool { PhotoReader.thumbnail(item, pixels: pixels) }
  }
}

private struct PhotoPreview: View {
  let item: Item
  let pixels: Int
  @State private var image: CGImage?
  @State private var missing = false

  var body: some View {
    ZStack {
      Color.wash
      if let image {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
      } else if missing {
        Label("Unavailable", systemImage: "photo").foregroundStyle(Color.muted)
      } else {
        ProgressView().controlSize(.small)
      }
    }.clipShape(RoundedRectangle(cornerRadius: 10))
      .task(id: item.identity) {
        image = nil
        missing = false
        let result = await PhotoPreviews.shared.load(item, pixels: pixels)
        guard !Task.isCancelled else { return }
        image = result
        missing = result == nil
      }
      .onDisappear { image = nil }
  }
}

@MainActor private final class PhotoTool: ObservableObject {
  @Published var folder = home.appendingPathComponent("Pictures")
  @Published var report: PhotoReport?
  @Published var current = 0
  @Published var selected = Set<String>()
  @Published var status = ""
  @Published private(set) var running = false
  private var task: Task<Void, Never>?
  private var generation = 0

  func stop() {
    generation += 1
    task?.cancel()
    task = nil
    running = false
    status = ""
  }

  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.directoryURL = folder
    panel.prompt = "Choose Folder"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    guard let path = Background.physicalPath(url) else {
      status = "Choose an accessible folder."
      return
    }
    guard path != folder.path else { return }
    stop()
    folder = URL(fileURLWithPath: path, isDirectory: true)
    selected.removeAll()
    report = nil
    current = 0
  }

  func scan() {
    stop()
    let id = generation
    let root = folder
    running = true
    let worker = Worker()
    let work = Task.detached(priority: .utility) {
      try PhotoReport.scan(folder: root, worker: worker) { done, total in
        Task { @MainActor in
          guard self.generation == id, self.running else { return }
          self.status = "\(done.formatted()) of \(total.formatted()) files checked"
        }
      }
    }
    task = Task {
      do {
        let result = try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
          worker.cancel()
        }
        guard id == generation else { return }
        current = 0
        selected.removeAll()
        report = result
        status = ""
      } catch {
        guard id == generation else { return }
        status = error.localizedDescription
      }
      running = false
      task = nil
    }
  }

  func trash(model: Model) {
    guard let snapshot = report, !selected.isEmpty, !running, !model.working,
      model.page == .duplicates
    else { return }
    let paths = selected
    let rules = model.exclusions
    model.working = true
    Task {
      defer { model.working = false }
      do {
        let failures = try await Task.detached(priority: .userInitiated) {
          try snapshot.move(paths, exclusions: rules) { url in
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
          }
        }.value
        let removed = paths.subtracting(failures)
        var updated = snapshot
        updated.discard(removed)
        selected.removeAll()
        report = updated
        current = max(0, min(current, updated.groups.count - 1))
        status = "\(removed.count) moved to Trash."
        if !failures.isEmpty {
          model.notice = Notice(
            title: "Some photos stayed in place",
            body: "Check permissions and rescan before trying again.\n"
              + failures.prefix(5).joined(separator: "\n"))
        }
      } catch {
        model.notice = Notice(title: "Nothing removed", body: error.localizedDescription)
      }
    }
  }
}

struct SimilarPhotos: View {
  @EnvironmentObject private var model: Model
  @StateObject private var tool = PhotoTool()
  @State private var preview: Item?
  @State private var reviewing = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 10) {
        Image(systemName: "folder.fill").foregroundStyle(Color.sea)
        Text(shortPath(tool.folder.path)).lineLimit(1).truncationMode(.middle).help(
          tool.folder.path)
        Spacer()
        ExclusionButton().disabled(tool.running)
        Button("Choose Folder…") { tool.choose() }.buttonStyle(.bordered).disabled(tool.running)
        if tool.running {
          Button("Cancel") { tool.stop() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered)
        } else {
          Button(tool.report == nil ? "Scan Photos" : "Rescan") { tool.scan() }
            .buttonStyle(ActionStyle()).keyboardShortcut("r", modifiers: .command)
        }
      }.padding(12).background(Color.wash, in: RoundedRectangle(cornerRadius: 10))
      if tool.running {
        WorkflowState(
          symbol: "photo.stack", title: "Comparing photos…",
          detail: tool.status.isEmpty ? "Finding local images" : tool.status, loading: true)
      } else {
        if !tool.status.isEmpty { Text(tool.status).foregroundStyle(Color.sea) }
        if let report = tool.report {
          results(report)
        } else {
          WorkflowState(
            symbol: "photo.stack", title: "Find similar photos",
            detail:
              "Compare up to 10,000 local JPEG, PNG and HEIC images. Choose a folder outside a Photos library. Nothing is selected automatically."
          )
        }
      }
    }.onDisappear { tool.stop() }
      .onChange(of: model.exclusions.paths) {
        tool.selected = tool.selected.filter { !model.exclusions.blocks($0) }
      }
      .sheet(item: $preview) { item in
        VStack(alignment: .leading, spacing: 14) {
          PhotoPreview(item: item, pixels: 1280).frame(height: 380)
          HStack {
            Text(item.name).sectionTitle().lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(size(item.bytes)).foregroundStyle(Color.muted)
            RevealButton(url: item.url)
          }
          Text(item.path).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
          HStack {
            Spacer()
            Button("Done") { preview = nil }.buttonStyle(ActionStyle()).keyboardShortcut(
              .cancelAction)
          }
        }.padding(20).frame(width: 620).sheetSurface()
      }
      .sheet(isPresented: $reviewing) { confirmation }
  }

  @ViewBuilder private func results(_ report: PhotoReport) -> some View {
    HStack {
      Text("\(report.compared.formatted()) compared · \(report.skipped.formatted()) skipped")
        .foregroundStyle(Color.muted).monospacedDigit()
      Spacer()
      if report.limited {
        Text("10,000 file limit · Choose a smaller folder").foregroundStyle(Color.caution)
      }
    }.font(.system(size: 12))
    if report.groups.isEmpty {
      WorkflowState(
        symbol: "photo.stack", title: "No groups to review",
        detail: "Skipped files and low-contrast photos weren’t compared. Try another folder.")
    } else {
      Text(
        "Similar photos can differ. Click a preview to compare details and keep at least one in each group."
      )
      .foregroundStyle(Color.muted)
      HStack(spacing: 12) {
        ScrollView {
          LazyVStack(spacing: 3) {
            ForEach(report.groups.indices, id: \.self) { index in
              let group = report.groups[index]
              Button {
                tool.current = index
              } label: {
                VStack(alignment: .leading, spacing: 5) {
                  Text("Group \(index+1)").fontWeight(.semibold)
                  Text("\(group.items.count) photos").foregroundStyle(Color.sea)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                  .background(
                    tool.current == index ? Color.selected : .clear,
                    in: RoundedRectangle(cornerRadius: 10)
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(TileStyle()).accessibilityAddTraits(
                index == tool.current ? .isSelected : [])
            }
          }.padding(6)
        }.frame(width: 135).listSurface()
        if report.groups.indices.contains(tool.current) { grid(report.groups[tool.current]) }
      }
      HStack {
        Text("\(tool.selected.count) selected across all groups").foregroundStyle(Color.muted)
        Spacer()
        if !tool.selected.isEmpty {
          Button("Clear") { tool.selected.removeAll() }.buttonStyle(.bordered)
        }
        Button("Review Selection") { reviewing = true }.buttonStyle(ActionStyle())
          .disabled(tool.selected.isEmpty)
      }
    }
  }

  private func grid(_ group: PhotoGroup) -> some View {
    let last = group.items.lazy.filter { !tool.selected.contains($0.id) }.prefix(2).count == 1
    return ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 184), spacing: 14)], spacing: 14) {
        ForEach(group.items) { item in
          let excluded = model.exclusions.blocks(item.path)
          let selected = tool.selected.contains(item.id)
          VStack(alignment: .leading, spacing: 6) {
            Button {
              preview = item
            } label: {
              PhotoPreview(item: item, pixels: 400).frame(height: 130)
            }.buttonStyle(TileStyle()).accessibilityLabel("Preview " + item.name)
            HStack(spacing: 5) {
              Toggle(
                item.name,
                isOn: Binding(
                  get: { selected },
                  set: { value in
                    if !value {
                      tool.selected.remove(item.id)
                    } else if !excluded && !last {
                      tool.selected.insert(item.id)
                    }
                  })
              ).toggleStyle(.checkbox).disabled(excluded || (!selected && last))
                .lineLimit(1).truncationMode(.middle).help(item.path)
              Spacer(minLength: 0)
              RevealButton(url: item.url)
            }
            Text(
              excluded ? "Excluded" : last && !selected ? "Keeping this photo" : size(item.bytes)
            )
            .foregroundStyle(Color.muted).font(.system(size: 12))
          }.padding(9).background(
            selected ? Color.selected : Color.surface,
            in: RoundedRectangle(cornerRadius: 12))
        }
      }.padding(10)
    }.listSurface().id(group.id)
  }

  private var confirmation: some View {
    let items =
      tool.report?.groups.flatMap { $0.items.filter { tool.selected.contains($0.id) } } ?? []
    return VStack(alignment: .leading, spacing: 14) {
      Text("Move \(items.count) similar \(items.count == 1 ? "photo" : "photos") to Trash?")
        .sectionTitle()
      Text(
        "These photos can contain unique details. Review every path, including other groups. Removing synced photos can affect your other devices."
      )
      .fixedSize(horizontal: false, vertical: true)
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 10) {
          ForEach(items) { item in
            Text(item.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Divider()
          }
        }
      }.frame(maxHeight: 230)
      HStack {
        Text(size(items.total)).foregroundStyle(Color.muted)
        Spacer()
        Button("Cancel") { reviewing = false }.keyboardShortcut(.cancelAction)
        Button("Move to Trash", role: .destructive) {
          reviewing = false
          tool.trash(model: model)
        }.buttonStyle(ActionStyle(color: Color.destructive)).disabled(items.isEmpty)
      }
    }.padding(24).frame(width: 540).sheetSurface()
  }
}
