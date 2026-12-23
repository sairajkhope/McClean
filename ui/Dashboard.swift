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
        load = Double(busy - b) / Double(totalTicks - t)
        samples = Array((samples + [load]).suffix(60))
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
    let capacity = disk?[.systemSize] as? Int64 ?? 1
    let free = disk?[.systemFreeSize] as? Int64 ?? 0
    readings = [
      Reading(
        id: "Storage", symbol: "internaldrive", tint: .sea,
        fraction: 1 - Double(free) / Double(capacity), note: "\(size(free)) free"),
      Reading(
        id: "Memory", symbol: "memorychip", tint: Color(0x537dda),
        fraction: Double(used) / Double(ram), note: "\(size(used)) used"),
      Reading(
        id: "CPU", symbol: "cpu", tint: Color(0x9967d8), fraction: load,
        note: "\(ProcessInfo.processInfo.activeProcessorCount) cores"),
    ]
  }
}

struct Metrics: View {
  @EnvironmentObject var stats: Stats
  var body: some View {
    HStack(spacing: 14) {
      ForEach(stats.readings) { r in
        HStack(spacing: 15) {
          ZStack {
            Circle().stroke(r.tint.opacity(0.13), lineWidth: 6)
            Circle().trim(from: 0, to: r.fraction).stroke(
              r.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round)
            ).rotationEffect(.degrees(-90))
            Image(systemName: r.symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(
              r.tint)
          }.frame(width: 54, height: 54)
          VStack(alignment: .leading, spacing: 4) {
            Text(r.id).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.muted)
            Text(
              r.id == "CPU" && stats.samples.isEmpty
                ? "…" : r.fraction.formatted(.percent.precision(.fractionLength(0)))
            ).font(.system(size: 23, weight: .semibold)).monospacedDigit()
            Text(r.note).font(.system(size: 12)).foregroundStyle(Color.muted)
          }.lineLimit(1)
          Spacer(minLength: 0)
        }.padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 110).panel()
      }
    }
  }
}

struct Dashboard: View {
  @EnvironmentObject var model: Model
  let quick: [(Page, UInt32, String)] = [
    (.large, 0x447bce, "Find bulky files"), (.duplicates, 0x9162d4, "Compare copies"),
    (.apps, 0xd97b38, "Remove apps"),
  ]
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Overview").heading()
        Spacer()
        Image(systemName: "clock.arrow.circlepath")
        if let last = model.lastScan {
          Text("Last scan \(last.formatted(date:.abbreviated,time:.shortened))")
        } else {
          Text("No scans yet")
        }
      }.font(.system(size: 13)).foregroundStyle(Color.muted).padding(.bottom, 23)
      ZStack(alignment: .leading) {
        Landscape()
        VStack(alignment: .leading, spacing: 11) {
          Text("Smart Scan").font(.system(size: 31, weight: .bold)).tracking(-0.8).foregroundStyle(
            Color(0x103b3e))
          Text("Find caches, logs and large downloads\nto free up space on your Mac.")
            .font(.system(size: 15)).lineSpacing(4).foregroundStyle(Color(0x385e60)).fixedSize()
          Button {
            model.go(.smart)
          } label: {
            Label("Start Scan", systemImage: "viewfinder").font(
              .system(size: 15, weight: .semibold)
            ).frame(width: 127, height: 25)
          }.buttonStyle(ActionStyle()).padding(.top, 10).keyboardShortcut(
            "s", modifiers: [.command, .shift])
        }.padding(.leading, 31)
      }.frame(minHeight: 212, maxHeight: 275).clipShape(RoundedRectangle(cornerRadius: 19))
      HStack {
        Text("System status").sectionTitle()
        Spacer()
        Button {
          model.go(.monitor)
        } label: {
          HStack(spacing: 5) {
            Text("View monitor")
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
          }
        }.foregroundStyle(Color.sea).font(.system(size: 13, weight: .medium))
      }.padding(.top, 29).padding(.bottom, 15)
      Metrics()
      Text("Quick tools").sectionTitle().padding(.top, 29).padding(.bottom, 15)
      HStack(spacing: 14) {
        ForEach(quick, id: \.0) { page, hex, note in
          Button {
            model.go(page)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: page.symbol).font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color(hex)).frame(width: 40, height: 40).background(
                  Color(hex).opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
              VStack(alignment: .leading, spacing: 5) {
                Text(page.rawValue).font(.system(size: 14, weight: .semibold))
                Text(note).font(.system(size: 12)).foregroundStyle(Color.muted)
              }
              Spacer(minLength: 0)
              Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.muted)
            }.padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 86).contentShape(
              Rectangle())
          }.buttonStyle(TileStyle())
        }
      }
      Spacer(minLength: 0)
    }
  }
}

struct Monitor: View {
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
          Text("Recent samples").foregroundStyle(Color.muted)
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
            let p = CGPoint(
              x: frame.width * CGFloat(60 - stats.samples.count + i) / 59,
              y: frame.height * (1 - value))
            if i == 0 { chart.move(to: p) } else { chart.addLine(to: p) }
          }
          ctx.stroke(chart, with: .color(.sea), lineWidth: 2)
        }.frame(height: 160)
        Text("Sampled every 2 seconds while this monitor is active. Memory use is an estimate.")
          .foregroundStyle(Color.muted)
      }.padding(22).panel()
      HStack {
        Text(ProcessInfo.processInfo.operatingSystemVersionString).foregroundStyle(Color.muted)
        Spacer()
        Button("Open Activity Monitor") {
          NSWorkspace.shared.open(
            URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
        }.buttonStyle(ActionStyle())
      }
      Spacer()
    }
  }
}
