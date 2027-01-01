import Darwin
import Foundation
import IOKit.ps

struct MenuBattery: Sendable {
  let percent: Int?
  let charging: Bool
  let external: Bool

  static func read() -> Self? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
    else { return nil }
    for source in sources {
      guard
        let data = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue()
          as? [String: Any], data[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
        data[kIOPSIsPresentKey] as? Bool != false
      else { continue }
      var percent: Int?
      if let capacity = data[kIOPSCurrentCapacityKey] as? Int,
        let maximum = data[kIOPSMaxCapacityKey] as? Int, maximum > 0, capacity >= 0
      {
        percent = Int((Double(min(capacity, maximum)) / Double(maximum) * 100).rounded())
      }
      return Self(
        percent: percent, charging: data[kIOPSIsChargingKey] as? Bool == true,
        external: data[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
    }
    return nil
  }
}

struct MenuTraffic: Equatable, Sendable {
  let received: UInt64
  let sent: UInt64
}

// Owned by the open popover. Only the previous sample survives between readings.
struct MenuNetwork: Sendable {
  private var previous: [UInt16: MenuTraffic] = [:]
  private var timestamp: TimeInterval = 0

  mutating func sample() -> MenuTraffic? {
    sample(counters: Self.counters(), at: ProcessInfo.processInfo.systemUptime)
  }

  mutating func sample(counters: [UInt16: MenuTraffic], at now: TimeInterval) -> MenuTraffic? {
    defer {
      previous = counters
      timestamp = now
    }
    let elapsed = now - timestamp
    guard elapsed > 0 else { return nil }
    var received = 0.0
    var sent = 0.0
    var measured = false
    for (index, new) in counters {
      // Never attribute an interface's lifetime bytes to a connect or counter reset.
      guard let old = previous[index], new.received >= old.received, new.sent >= old.sent
      else { continue }
      received += Double(new.received - old.received)
      sent += Double(new.sent - old.sent)
      measured = true
    }
    guard measured, let down = UInt64(exactly: (received / elapsed).rounded()),
      let up = UInt64(exactly: (sent / elapsed).rounded())
    else { return nil }
    return MenuTraffic(received: down, sent: up)
  }

  // NET_RT_IFLIST2 provides 64-bit counters, unlike getifaddrs' 32-bit if_data.
  private static func counters() -> [UInt16: MenuTraffic] {
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
    let count = UInt32(mib.count)
    var length = 0
    guard sysctl(&mib, count, nil, &length, nil, 0) == 0, length > 0 else { return [:] }
    var buffer = [UInt8](repeating: 0, count: length)
    guard sysctl(&mib, count, &buffer, &length, nil, 0) == 0, length <= buffer.count
    else { return [:] }
    return buffer.withUnsafeBytes { bytes in
      var totals: [UInt16: MenuTraffic] = [:]
      var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
      var offset = 0
      while length - offset >= 4 {
        let size = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        guard size >= 4, size <= length - offset else { break }
        defer { offset += size }
        guard bytes[offset + 3] == RTM_IFINFO2, size >= MemoryLayout<if_msghdr2>.size else {
          continue
        }
        let record = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
        let required = IFF_UP | IFF_RUNNING
        guard record.ifm_flags & required == required else { continue }
        // Include Ethernet and Wi-Fi once per interface, excluding VPNs, bridges and loopback.
        guard if_indextoname(UInt32(record.ifm_index), &name) != nil,
          let adapter = String(validatingCString: name), adapter.hasPrefix("en"),
          adapter.count > 2, adapter.dropFirst(2).allSatisfy(\.isNumber)
        else { continue }
        totals[record.ifm_index] = MenuTraffic(
          received: record.ifm_data.ifi_ibytes,
          sent: record.ifm_data.ifi_obytes)
      }
      return totals
    }
  }
}
