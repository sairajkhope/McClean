import IOKit
import SwiftUI

struct MenuAccessory: Identifiable, Sendable {
  let id: UInt64
  let name: String
  let percent: Int

  init?(id: UInt64, name: String?, transport: String?, level: Int?) {
    guard transport?.lowercased().hasPrefix("bluetooth") == true,
      let level, (0...100).contains(level)
    else { return nil }
    self.id = id
    self.name = name.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) } ?? "Bluetooth device"
    self.percent = level
  }

  // Restrict reads to three local HID properties. Never pair or open the accessory.
  static func read() async -> [Self] {
    // Some drivers report battery percentage only on their event service.
    let primary = devices("IOHIDDevice")
    return primary.isEmpty ? devices("IOHIDEventService") : primary
  }

  private static func devices(_ className: String) -> [Self] {
    var devices = [Self]()
    var iterator: io_iterator_t = 0
    guard let matching = IOServiceMatching(className),
      IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
    else { return [] }
    defer { IOObjectRelease(iterator) }
    while !Task.isCancelled {
      let entry = IOIteratorNext(iterator)
      guard entry != 0 else { break }
      defer { IOObjectRelease(entry) }
      func field(_ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?
          .takeRetainedValue()
      }
      var id: UInt64 = 0
      guard let percent = field("BatteryPercent") as? Int,
        IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS,
        let device = Self(
          id: id, name: field("Product") as? String,
          transport: field("Transport") as? String, level: percent)
      else { continue }
      devices.append(device)
    }
    return devices.sorted { $0.name < $1.name }
  }
}

struct MenuAccessories: View {
  let visible: Bool
  @State private var devices: [MenuAccessory]?
  @State private var refresh = false
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text("Bluetooth accessories").sectionTitle()
        Spacer()
        Button {
          refresh.toggle()
        } label: {
          Image(systemName: "arrow.clockwise").frame(width: 24, height: 24)
        }.accessibilityLabel("Refresh accessories")
      }
      if let devices {
        if devices.isEmpty {
          Text("No Bluetooth battery levels reported by macOS.").foregroundStyle(Color.muted)
            .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(devices) { device in
          HStack {
            Text(device.name).lineLimit(1)
            Spacer()
            Text("\(device.percent)%").monospacedDigit().foregroundStyle(Color.sea)
          }
        }
      } else {
        Text("Checking accessories…").foregroundStyle(Color.muted)
      }
    }.padding(15).panel().task(id: [visible, refresh]) {
      guard visible else { return }
      let list = await MenuAccessory.read()
      if !Task.isCancelled { devices = list }
    }
  }
}

struct MenuDrive: Identifiable, Sendable {
  let url: URL
  let name: String
  let uuid: String?
  let ejectable: Bool
  let capacity: Int64?
  let free: Int64?
  var id: String { url.path }

  static func eligible(_ url: URL, external: Bool?, local: Bool?) -> Bool {
    url.isFileURL && url.standardized.path == url.path
      && url.deletingLastPathComponent().path == "/Volumes"
      && external == true && local == true
  }

  func canEject(_ current: Self) -> Bool {
    ejectable && current.ejectable && uuid?.isEmpty == false && uuid == current.uuid
      && id == current.id && name == current.name
  }

  static func list() async -> [Self] {
    let keys: Set<URLResourceKey> = [
      .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsEjectableKey,
      .volumeNameKey, .volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeUUIDStringKey,
    ]
    let urls =
      FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: nil,
        options: .skipHiddenVolumes) ?? []
    return urls.compactMap { url in
      guard !Task.isCancelled, url.deletingLastPathComponent().path == "/Volumes",
        let flags = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey]),
        eligible(url, external: flags.volumeIsInternal.map { !$0 }, local: flags.volumeIsLocal),
        let info = try? url.resourceValues(forKeys: keys)
      else { return nil }
      return Self(
        url: url, name: info.volumeName ?? url.lastPathComponent,
        uuid: info.volumeUUIDString, ejectable: info.volumeIsEjectable == true,
        capacity: info.volumeTotalCapacity.map(Int64.init),
        free: info.volumeAvailableCapacity.map(Int64.init))
    }.sorted { $0.name < $1.name }
  }

  func eject() async throws {
    guard let current = await Self.list().first(where: { canEject($0) }),
      Background.physicalPath(current.url) == current.id
    else {
      throw ToolError("Drive changed. Refresh the list and check the volume.")
    }
    try Task.checkCancellation()
    try NSWorkspace.shared.unmountAndEjectDevice(at: current.url)
  }
}

struct MenuDrives: View {
  let visible: Bool
  @State private var volumes: [MenuDrive]?
  @State private var confirmation: MenuDrive?
  @State private var busy = false
  @State private var message: String?
  @State private var refresh = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Connected volumes").sectionTitle()
        Spacer()
        Button("Refresh") {
          confirmation = nil
          message = nil
          refresh.toggle()
        }
        .foregroundStyle(Color.sea).disabled(busy)
      }
      if let message { Text(message).fixedSize(horizontal: false, vertical: true) }
      if let volumes {
        if volumes.isEmpty {
          WorkflowState(
            symbol: "externaldrive", title: "No external drives",
            detail: "Connected local volumes appear here."
          ).frame(height: 190).panel()
        }
        ForEach(volumes) { volume in
          VStack(alignment: .leading, spacing: 10) {
            HStack {
              Image(systemName: "externaldrive").foregroundStyle(Color.sea)
              Text(volume.name).fontWeight(.semibold).lineLimit(1)
              Spacer()
              Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([volume.url])
              }.foregroundStyle(Color.sea)
            }
            if let free = volume.free, let capacity = volume.capacity, capacity > 0 {
              Text("\(size(free)) free of \(size(capacity))").monospacedDigit()
              MenuBarMeter(value: 1 - Double(free) / Double(capacity))
            } else {
              Text("Capacity unavailable").foregroundStyle(Color.muted)
            }
            if let confirmation, confirmation.id == volume.id {
              Text(
                "Eject \(volume.name)? Close files first. Other volumes on this device may also disconnect."
              )
              .fixedSize(horizontal: false, vertical: true)
              HStack {
                Button("Cancel") { self.confirmation = nil }.buttonStyle(.bordered)
                Spacer()
                Button("Confirm Eject") { eject(confirmation) }.buttonStyle(.bordered)
              }
            } else if volume.canEject(volume) {
              Button {
                confirmation = volume
              } label: {
                Label("Eject…", systemImage: "eject")
              }.foregroundStyle(Color.sea)
            } else {
              Text("Manage in Finder").foregroundStyle(Color.muted)
            }
          }.padding(16).panel().disabled(busy)
        }
      } else {
        ProgressView("Checking drives…")
      }
    }.task(id: [visible, refresh]) {
      guard visible else { return }
      let found = await MenuDrive.list()
      if !Task.isCancelled { volumes = found }
    }
  }

  private func eject(_ volume: MenuDrive) {
    guard !busy, visible else { return }
    busy = true
    message = "Ejecting…"
    Task {
      do {
        try await volume.eject()
        message = "Ejected \(volume.name)."
      } catch {
        message =
          (error as? ToolError)?.errorDescription
          ?? "Couldn’t eject. Close files and try again in Finder."
      }
      confirmation = nil
      busy = false
      refresh.toggle()
    }
  }
}
