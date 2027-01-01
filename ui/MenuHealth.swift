import SwiftUI

struct MenuHealth {
  struct Factor: Identifiable {
    let id: String
    let detail: String
    let okay: Bool?
  }
  let factors: [Factor]
  var score: String {
    let checks = factors.compactMap(\.okay)
    return checks.isEmpty ? "—" : "\(checks.filter { $0 }.count)/\(checks.count)"
  }

  init(
    _ vitals: MenuVitals, thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
  ) {
    func usage(_ title: String, _ fraction: Double?, _ limit: Double, _ note: String) -> Factor {
      let info = fraction?.formatted(.percent.precision(.fractionLength(1))) ?? "No reading"
      return Factor(id: title, detail: info + " · " + note, okay: fraction.map { $0 < limit })
    }
    let recent = vitals.loads.suffix(5)
    let average = recent.count == 5 ? recent.reduce(0, +) / Double(recent.count) : nil
    var heat: Bool?
    switch thermal {
    case .nominal, .fair: heat = true
    case .serious, .critical: heat = false
    @unknown default: heat = nil
    }
    let temperature =
      switch thermal {
      case .nominal: "Normal"
      case .fair: "Fair"
      case .serious: "Serious"
      case .critical: "Critical"
      @unknown default: "Unknown"
      }
    factors = [
      usage(
        "Storage", vitals.disk?.note == "Unavailable" ? nil : vitals.disk?.fraction,
        0.9, "Flag at 90% used"),
      usage("Memory", vitals.memory?.fraction, 0.9, "Flag at 90% used"),
      usage("CPU · last 5 readings", average, 0.85, "Flag at 85% busy"),
      Factor(id: "Thermal state", detail: temperature + " · Flag serious or critical", okay: heat),
    ]
  }
}

struct MenuHealthPanel: View {
  let vitals: MenuVitals
  var body: some View {
    let health = MenuHealth(vitals)
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Resource checks").sectionTitle()
        Spacer()
        Text(health.score).heading().monospacedDigit()
      }
      VStack(alignment: .leading, spacing: 14) {
        ForEach(health.factors) { factor in
          HStack(spacing: 12) {
            let image =
              factor.okay == nil
              ? "minus.circle"
              : factor.okay == true ? "checkmark.circle.fill" : "exclamationmark.circle"
            Image(systemName: image)
              .foregroundStyle(factor.okay == false ? Color.caution : Color.sea)
              .accessibilityLabel(
                factor.okay == nil ? "Unavailable" : factor.okay == true ? "OK" : "Review")
            VStack(alignment: .leading, spacing: 3) {
              Text(factor.id).fontWeight(.medium)
              Text(factor.detail).font(.system(size: 12)).foregroundStyle(Color.muted)
            }
            Spacer()
          }
        }
      }.padding(16).panel()
      Text(
        "Score counts available checks below these thresholds. Busy apps and cached memory can be normal. This is a resource snapshot only."
      )
      .fixedSize(horizontal: false, vertical: true).font(.system(size: 12)).foregroundStyle(
        Color.muted)
    }
  }
}
