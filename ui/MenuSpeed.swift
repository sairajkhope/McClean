import SwiftUI

struct MenuSpeed: Sendable {
  let down, up: Double
  let responsiveness: Double?

  static func parse(_ data: Data) -> Self? {
    struct Measurement: Decodable {
      let dlThroughput, ulThroughput: Double
      let responsiveness: Double?
    }
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    guard let result = try? decoder.decode(Measurement.self, from: data),
      result.dlThroughput >= 0, result.ulThroughput >= 0,
      result.dlThroughput.isFinite, result.ulThroughput.isFinite
    else { return nil }
    return Self(
      down: result.dlThroughput / 1e6, up: result.ulThroughput / 1e6,
      responsiveness: result.responsiveness.flatMap { $0.isFinite && $0 > 0 ? $0 : nil })
  }
}

@MainActor final class SpeedTest: ObservableObject {
  enum State {
    case idle, confirm, running
    case ready(MenuSpeed)
    case failed
  }
  @Published private(set) var state = State.idle
  private var active: Process?
  deinit { if let active, active.isRunning { active.terminate() } }

  func prepare() {
    guard active == nil else { return }
    state = .confirm
  }

  func reset() {
    if let active, active.isRunning { active.terminate() }
    active = nil
    state = .idle
  }

  func start() {
    guard case .confirm = state, active == nil else { return }
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/networkQuality")
    process.arguments = ["-c"]
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardOutput = output
    process.qualityOfService = .utility
    do { try process.run() } catch {
      state = .failed
      return
    }
    state = .running
    active = process
    DispatchQueue.global().asyncAfter(deadline: .now() + 45) { [weak process] in
      if let process, process.isRunning { process.terminate() }
    }
    Task { [weak self] in
      let result = await Self.read(process, output)
      guard let self, self.active === process else { return }
      self.active = nil
      self.state = result.map(State.ready) ?? .failed
    }
  }

  nonisolated private static func read(_ process: Process, _ pipe: Pipe) async -> MenuSpeed? {
    let reader = pipe.fileHandleForReading
    var data = Data()
    do {
      while let chunk = try reader.read(upToCount: 65536), !chunk.isEmpty {
        guard data.count + chunk.count <= 512 * 1024 else { throw ToolError("Output too large.") }
        data += chunk
      }
    } catch {
      try? reader.close()
      if process.isRunning { process.terminate() }
      return nil
    }
    process.waitUntilExit()
    return process.terminationStatus == 0 ? MenuSpeed.parse(data) : nil
  }
}

struct MenuSpeedPanel: View {
  let visible: Bool
  @StateObject private var test = SpeedTest()
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("Internet speed", systemImage: "speedometer").fontWeight(.medium)
        Spacer()
        switch test.state {
        case .confirm, .running:
          Button("Cancel") { test.reset() }.buttonStyle(.bordered)
        default:
          Button("Test speed…") { test.prepare() }.foregroundStyle(Color.sea)
        }
      }
      switch test.state {
      case .idle: EmptyView()
      case .confirm:
        Text(
          "Apple’s networkQuality test uploads and downloads data over the internet. It may use substantial data on a metered connection."
        )
        .fixedSize(horizontal: false, vertical: true)
        Button("Run Internet Test") { if visible { test.start() } }.buttonStyle(ActionStyle())
      case .running: ProgressView("Testing upload and download…").controlSize(.small)
      case .failed:
        Text("Test unavailable. Check your connection and try again.").foregroundStyle(
          Color.caution)
      case .ready(let speed):
        HStack {
          Label(
            speed.down.formatted(.number.precision(.fractionLength(1))) + " Mbps",
            systemImage: "arrow.down"
          ).accessibilityLabel("Download \(speed.down, specifier: "%.1f") Mbps")
          Spacer()
          Label(
            speed.up.formatted(.number.precision(.fractionLength(1))) + " Mbps",
            systemImage: "arrow.up"
          ).accessibilityLabel("Upload \(speed.up, specifier: "%.1f") Mbps")
        }.monospacedDigit().fontWeight(.medium)
        if let rpm = speed.responsiveness {
          Text("Responsiveness · \(rpm, specifier: "%.0f") round trips/min")
            .font(.system(size: 12)).foregroundStyle(Color.muted)
        }
      }
    }.padding(15).panel()
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification))
    {
      _ in test.reset()
    }
      .onDisappear { test.reset() }
      .onChange(of: visible) { if !visible { test.reset() } }
  }
}
