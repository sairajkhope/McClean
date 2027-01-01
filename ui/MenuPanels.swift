import SwiftUI

struct MenuChevron: View {
  var body: some View {
    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
      .foregroundStyle(Color.muted).accessibilityHidden(true)
  }
}

private func percent(_ value: Double) -> String {
  value.formatted(.percent.precision(.fractionLength(0)))
}

struct MenuBarMeter: View {
  let value: Double
  var inverted = false
  var body: some View {
    GeometryReader { proxy in
      Capsule().fill(inverted ? Color.white.opacity(0.16) : Color.wash)
        .overlay(alignment: .leading) {
          Capsule().fill(inverted ? Color.citron : Color.sea)
            .frame(width: proxy.size.width * min(1, max(0, value)))
        }
    }.frame(height: 6).accessibilityHidden(true)
  }
}

struct MenuStorage: View {
  let disk: Reading?
  var body: some View {
    VStack(spacing: 9) {
      HStack {
        Image(systemName: "internaldrive")
        Text("Storage").fontWeight(.medium)
        Spacer()
        Text((disk?.fraction ?? 0) > 0.9 ? "Low space · Review" : "Explore")
          .font(.system(size: 12, weight: .medium))
        Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
      }
      HStack(alignment: .firstTextBaseline) {
        Text(disk?.note ?? "—").font(.system(size: 25, weight: .semibold))
          .tracking(-0.8)
        Spacer()
        if let disk, disk.note != "Unavailable" {
          Text("\(percent(disk.fraction)) used").foregroundStyle(.white.opacity(0.8))
        }
      }.lineLimit(1).minimumScaleFactor(0.8).monospacedDigit()
      MenuBarMeter(value: disk?.fraction ?? 0, inverted: true)
    }.foregroundStyle(Color.white).padding(.horizontal, 16).frame(height: 98)
      .background(Color.ink, in: RoundedRectangle(cornerRadius: 16))
      .contentShape(Rectangle()).accessibilityHint("Open Space Explorer")
  }
}

struct MenuTile: View {
  let metric: MenuMetric
  let vitals: MenuVitals

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 6) {
        Image(systemName: metric.icon).foregroundStyle(Color.sea)
        Text(metric.rawValue)
        Spacer()
        MenuChevron()
      }.font(.system(size: 13, weight: .medium))
      Group {
        switch metric {
        case .health, .drives: EmptyView()
        case .processor:
          HStack {
            reading(vitals.loads.last.map(percent) ?? "—")
            MenuChart(points: vitals.loads).frame(height: 28)
          }
        case .memory:
          HStack {
            reading(vitals.memory?.note ?? "—")
            Spacer(minLength: 1)
            if let fraction = vitals.memory?.fraction {
              Circle().stroke(Color.wash, lineWidth: 4)
                .overlay {
                  Circle().trim(from: 0, to: min(1, max(0, fraction)))
                    .stroke(Color.sea, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                }.frame(width: 26, height: 26).padding(.trailing, 2)
                .accessibilityHidden(true)
            }
          }
        case .battery:
          if let level = vitals.battery?.percent {
            HStack(alignment: .firstTextBaseline) {
              reading("\(level)%")
              Text(vitals.powerSource).font(.system(size: 12)).foregroundStyle(Color.muted)
            }
          } else {
            Text(vitals.powerSource).foregroundStyle(Color.muted)
          }
        case .network:
          if let speed = vitals.traffic.last {
            VStack(alignment: .leading, spacing: 1) {
              speedLine("arrow.down", "Download", speed.received)
              speedLine("arrow.up", "Upload", speed.sent)
            }
          } else {
            Text(vitals.sampling ? "Sampling…" : "No interface data").foregroundStyle(Color.muted)
          }
        }
      }.frame(height: 34)
    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.78).padding(.horizontal, 12)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .contentShape(Rectangle())
  }
  private func reading(_ text: String) -> some View {
    Text(text).font(.system(size: 20, weight: .semibold)).tracking(-0.6).layoutPriority(1)
  }
  private func speedLine(_ symbol: String, _ title: String, _ value: UInt64) -> some View {
    HStack(spacing: 7) {
      Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.sea).accessibilityLabel(title)
      Text(MenuVitals.rate(value)).font(.system(size: 13, weight: .medium))
    }
  }
}

struct MenuDetail: View {
  let metric: MenuMetric
  let vitals: MenuVitals
  let visible: Bool
  let go: (Page) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var error = false

  var body: some View {
    VStack(spacing: 12) {
      switch metric {
      case .health:
        MenuHealthPanel(vitals: vitals)
        link("System Monitor", Page.monitor.symbol) { go(.monitor) }
      case .drives:
        MenuDrives(visible: visible)
        link("Open Space Explorer", Page.space.symbol) { go(.space) }
      case .processor, .memory:
        let cpu = metric == .processor
        let points = cpu ? vitals.loads : vitals.memoryLoads
        let note = cpu ? vitals.processor?.note : vitals.memory?.note
        chart(
          cpu ? "Total CPU activity" : "Memory in use",
          points.last.map(percent) ?? "—", note ?? "", points)
        MenuApps(metric: cpu ? .processor : .memory, visible: visible).id(metric)
        HStack {
          link("System Monitor", Page.monitor.symbol) { go(.monitor) }
          link("Activity Monitor", "arrow.up.right") {
            let app = NSWorkspace.shared.urlForApplication(
              withBundleIdentifier: "com.apple.ActivityMonitor")
            launch(app)
          }
        }
      case .battery:
        power
        MenuAccessories(visible: visible)
        link("Open Battery Detective", Page.battery.symbol) { go(.battery) }
      case .network:
        throughput("Download", \.received)
        throughput("Upload", \.sent)
        MenuSpeedPanel(visible: visible)
        Text(
          "Traffic on active Wi-Fi and Ethernet interfaces. Peaks cover the most recent 30 samples while this menu is open."
        )
        .font(.system(size: 12)).foregroundStyle(Color.muted)
        .fixedSize(horizontal: false, vertical: true)
        link("Network Settings", "arrow.up.right") {
          launch(URL(string: "x-apple.systempreferences:com.apple.Network-Settings.extension"))
        }
      }
      if error { Text("Couldn’t open this shortcut.").foregroundStyle(Color.caution) }
    }.padding(1)
  }

  private func chart(
    _ title: String, _ value: String, _ note: String, _ points: [Double], maximum: Double = 1
  )
    -> some View
  {
    VStack(alignment: .leading, spacing: 7) {
      Text(title).fontWeight(.medium)
      HStack(alignment: .firstTextBaseline) {
        Text(value).font(.system(size: 23, weight: .semibold)).tracking(-0.5)
        Spacer()
        Text(note).font(.system(size: 12)).foregroundStyle(Color.muted)
      }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
      MenuChart(points: points, maxValue: maximum).frame(height: 45)
    }.padding(15).panel()
  }

  private func throughput(_ title: String, _ key: KeyPath<MenuTraffic, UInt64>) -> some View {
    let speed = vitals.traffic.map { $0[keyPath: key] }
    let peak = speed.max()
    let absent = vitals.sampling ? "Sampling…" : "No interface data"
    return chart(
      title, speed.last.map(MenuVitals.rate) ?? absent,
      peak.map { "Peak " + MenuVitals.rate($0) } ?? "", speed.map { Double($0) },
      maximum: Double(peak ?? 1))
  }

  private var power: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Battery charge").fontWeight(.medium)
      Text(vitals.battery?.percent.map { "\($0)%" } ?? "Unavailable").heading().monospacedDigit()
      if let level = vitals.battery?.percent {
        MenuBarMeter(value: Double(level) / 100)
      }
      Divider()
      row("Power source", vitals.powerSource)
      row("Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled ? "On" : "Off")
      row("Thermal state", thermalState)
    }.padding(16).panel()
  }

  private var thermalState: String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: "Normal"
    case .fair: "Fair"
    case .serious: "Serious"
    case .critical: "Critical"
    @unknown default: "Unknown"
    }
  }

  private func row(_ title: String, _ note: String) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(note).foregroundStyle(Color.muted)
    }
  }

  private func link(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View
  {
    Button(action: action) {
      Label(title, systemImage: symbol)
        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.sea)
        .lineLimit(1).minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity).frame(height: 36).contentShape(Rectangle())
    }
  }

  private func launch(_ url: URL?) {
    if let url, NSWorkspace.shared.open(url) { dismiss() } else { error = true }
  }
}
