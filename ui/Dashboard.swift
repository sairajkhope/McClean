import Darwin
import SwiftUI

struct Reading: Identifiable {
  let id: String
  let symbol: String
  let tint: Color
  let fraction: Double
  let note: String
}

@MainActor final class Stats: ObservableObject {
  @Published var readings = [Reading]()
  @Published var samples = [Double]()
  private var previous: (UInt64, UInt64)?
  init() { refresh() }
  func reset() {
    samples = []
    previous = nil
    refresh()
  }
  func refresh() {
    let port = mach_host_self()
    defer { mach_port_deallocate(mach_task_self_, port) }
    var cpu = host_cpu_load_info()
    var n = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / 4)
    let result = withUnsafeMutablePointer(to: &cpu) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
        host_statistics(port, HOST_CPU_LOAD_INFO, $0, &n)
      }
    }
    let (user, system, idle, nice) = cpu.cpu_ticks
    let busy = UInt64(user) + UInt64(system) + UInt64(nice)
    let totalTicks = busy + UInt64(idle)
    var load = 0.0
    if result == KERN_SUCCESS {
      if let (b, t) = previous, totalTicks > t, busy >= b {
        load = min(1, Double(busy - b) / Double(totalTicks - t))
        if samples.count >= 60 { samples.removeFirst() }
        samples.append(load)
      }
      previous = (busy, totalTicks)
    }
    var vm = vm_statistics64()
    n = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / 4)
    _ = withUnsafeMutablePointer(to: &vm) { p in
      p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
        host_statistics64(port, HOST_VM_INFO64, $0, &n)
      }
    }
    let ram = Int64(ProcessInfo.processInfo.physicalMemory)
    let used = min(
      ram,
      (Int64(vm.internal_page_count) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)
        - Int64(vm.purgeable_count)) * Int64(vm_kernel_page_size))
    let disk = try? FileManager.default.attributesOfFileSystem(forPath: home.path)
    let capacity = disk?[.systemSize] as? Int64 ?? 0
    let known = capacity > 0 && disk?[.systemFreeSize] is Int64
    let free = disk?[.systemFreeSize] as? Int64 ?? 0
    readings = [
      Reading(
        id: "Storage", symbol: "internaldrive", tint: .sea,
        fraction: known ? 1 - Double(free) / Double(capacity) : 0,
        note: known ? "\(size(free)) free" : "Unavailable"),
      Reading(
        id: "Memory", symbol: "memorychip", tint: Color(0x858d70),
        fraction: Double(used) / Double(ram), note: "\(size(used)) used"),
      Reading(
        id: "CPU", symbol: "cpu", tint: Color(0x59624b), fraction: load,
        note: "\(ProcessInfo.processInfo.activeProcessorCount) cores"),
    ]
  }
}

struct Metrics: View {
  @EnvironmentObject var stats: Stats
  var body: some View {
    HStack(spacing: 0) {
      ForEach(Array(stats.readings.enumerated()), id: \.element.id) { index, reading in
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 7) {
            Image(systemName: reading.symbol).font(.system(size: 13, weight: .medium))
            Text(reading.id).font(.system(size: 12, weight: .medium))
          }.foregroundStyle(Color.muted)
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(
              reading.id == "CPU" && stats.samples.isEmpty || reading.note == "Unavailable"
                ? "—" : reading.fraction.formatted(.percent.precision(.fractionLength(0)))
            ).font(.system(size: 28, weight: .medium)).tracking(-1).monospacedDigit()
            Text(reading.id == "CPU" ? "active" : "used")
              .font(.system(size: 11)).foregroundStyle(Color.muted)
          }
          GeometryReader { proxy in
            Capsule().fill(Color.wash)
              .overlay(alignment: .leading) {
                Capsule().fill(reading.tint)
                  .frame(width: proxy.size.width * min(1, max(0, reading.fraction)))
              }
          }.frame(height: 3).accessibilityHidden(true)
          Text(reading.note).font(.system(size: 11.5)).foregroundStyle(Color.muted)
            .lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 22)
          .padding(.vertical, 17)
          .accessibilityElement(children: .combine)
        if index < stats.readings.count - 1 {
          Rectangle().fill(Color.divider).frame(width: 1, height: 88)
        }
      }
    }.panel()
  }
}

struct Dashboard: View {
  @EnvironmentObject var model: Model
  private let quick: [(Page, String)] = [
    (.large, "Find the space-takers"), (.duplicates, "Keep just what you need"),
    (.apps, "Leave no leftovers"),
  ]
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .center) {
          VStack(alignment: .leading, spacing: 4) {
            Text("Overview").heading()
            Text("A little clarity for your Mac.")
              .font(.system(size: 12.5)).foregroundStyle(Color.muted)
          }
          Spacer()
          Label("On-device, by design", systemImage: "lock")
            .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.muted)
        }.padding(.bottom, 20)
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 9) {
            Label("SMART SCAN", systemImage: "bolt.fill")
              .font(.system(size: 10, weight: .semibold)).tracking(1.6)
              .foregroundStyle(Color.sea)
            Text("Make room\nfor what’s next.")
              .font(.system(size: 34, weight: .semibold)).tracking(-1.5).lineSpacing(-2)
              .fixedSize(horizontal: false, vertical: true)
            Text(
              "Check clutter, duplicates and protection.\nReview each result before taking action."
            )
            .font(.system(size: 12.5)).lineSpacing(4).foregroundStyle(Color(0x666d50))
            .fixedSize(horizontal: false, vertical: true)
            Button {
              model.go(.smart)
            } label: {
              HStack(spacing: 21) {
                Text("Start Smart Scan")
                Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
              }
            }.buttonStyle(ActionStyle()).padding(.top, 6)
              .keyboardShortcut("s", modifiers: [.command, .shift])
          }.frame(maxWidth: .infinity, alignment: .leading)
          LightningField().frame(width: 225)
        }.padding(.horizontal, 28).padding(.vertical, 22).frame(minHeight: 250)
          .background(Color(0xeff2da), in: RoundedRectangle(cornerRadius: 22))
          .clipShape(RoundedRectangle(cornerRadius: 22))
        GrowthBanner()
        HStack {
          Text("At a glance").sectionTitle()
          Spacer()
          Button {
            model.go(.monitor)
          } label: {
            HStack(spacing: 6) {
              Text("Open system monitor")
              Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
            }
          }.foregroundStyle(Color.sea).font(.system(size: 11.5, weight: .medium))
        }.padding(.top, 22).padding(.bottom, 12)
        Metrics()
        HStack {
          Text("A place for everything").sectionTitle()
          Spacer()
          Text("A few good places to start").font(.system(size: 11)).foregroundStyle(Color.muted)
        }.padding(.top, 22).padding(.bottom, 12)
        HStack(spacing: 0) {
          ForEach(Array(quick.enumerated()), id: \.element.0) { index, tool in
            Button {
              model.go(tool.0)
            } label: {
              HStack(spacing: 10) {
                Image(systemName: tool.0.symbol).font(.system(size: 17, weight: .regular))
                  .foregroundStyle(Color.sea).frame(width: 32, height: 38)
                VStack(alignment: .leading, spacing: 4) {
                  Text(tool.0.rawValue).font(.system(size: 12.5, weight: .semibold))
                  Text(tool.1).font(.system(size: 10.5)).foregroundStyle(Color.muted)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.system(size: 10))
                  .foregroundStyle(Color.muted)
              }.padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 62)
                .contentShape(Rectangle())
            }.buttonStyle(TileStyle())
            if index < quick.count - 1 {
              Rectangle().fill(Color.divider).frame(width: 1, height: 34).padding(.horizontal, 3)
            }
          }
        }.padding(6).panel()
        HStack(spacing: 5) {
          Image(systemName: "checkmark.circle").foregroundStyle(Color.sea)
          Text("Nothing moves without your review.")
          Spacer()
          if let last = model.lastScan {
            Text("Last scan · " + last.formatted(date: .abbreviated, time: .omitted))
          } else {
            Text("Ready for your first scan")
          }
        }.font(.system(size: 10.5)).foregroundStyle(Color.muted).padding(.top, 13)
      }.padding(.bottom, 1)
    }.scrollIndicators(.hidden)
  }
}

struct Monitor: View {
  @State private var resources = false
  @State private var maintenance = false
  @AppStorage("companion") var companion = false
  @EnvironmentObject var stats: Stats
  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack {
        Text("System Monitor").heading()
        Spacer()
        Toggle("Show in menu bar", isOn: $companion).toggleStyle(.switch)
      }
      Metrics()
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("CPU activity").sectionTitle()
          Spacer()
          Text(stats.samples.isEmpty ? "Sampling…" : "\(stats.samples.count) of 60 samples")
            .monospacedDigit().foregroundStyle(Color.muted)
        }
        Canvas { ctx, frame in
          var chart = Path()
          for i in 0...4 {
            let y = frame.height * CGFloat(i) / 4
            var grid = Path()
            grid.move(to: .init(x: 0, y: y))
            grid.addLine(to: .init(x: frame.width, y: y))
            ctx.stroke(grid, with: .color(.divider), lineWidth: 1)
          }
          for (i, value) in stats.samples.enumerated() {
            let x = frame.width * CGFloat(60 - stats.samples.count + i) / CGFloat(59)
            let y = frame.height * (1 - CGFloat(value))
            let p = CGPoint(x: x, y: y)
            if i == 0 { chart.move(to: p) } else { chart.addLine(to: p) }
          }
          ctx.stroke(chart, with: .color(.sea), lineWidth: 2)
        }.frame(height: 160).accessibilityLabel("CPU activity")
          .accessibilityValue(
            stats.samples.last?.formatted(.percent.precision(.fractionLength(0))) ?? "Sampling")
        Text("Sampled every 2 seconds while this monitor is active. Memory use is an estimate.")
          .foregroundStyle(Color.muted)
      }.padding(22).panel()
      HStack {
        Button("Resource Detective") { resources = true }.buttonStyle(.bordered)
          .sheet(isPresented: $resources) { MenuResourcePanel() }
        Button("Maintenance") { maintenance = true }.buttonStyle(.bordered)
          .sheet(isPresented: $maintenance) { SystemCare() }
        Spacer()
        Button("Open Activity Monitor") {
          NSWorkspace.shared.open(
            URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }.buttonStyle(ActionStyle())
      }
      Text(ProcessInfo.processInfo.operatingSystemVersionString).font(.caption).foregroundStyle(
        Color.muted)
      Spacer(minLength: 0)
    }
  }
}
