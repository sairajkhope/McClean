import Foundation

@MainActor func menuTests() {
  menuDeviceTests()
  menuHistoryTests()
  // Counter baselines belong to an interface and a popover session. A newly
  // plugged adapter or reset never adds a lifetime of bytes to this interval.
  var network = MenuNetwork()
  let first = MenuTraffic(received: 1000, sent: 1200)
  let second = MenuTraffic(received: 1500, sent: 1260)
  let third = MenuTraffic(received: 1700, sent: 1700)
  precondition(network.sample(counters: [1: first], at: 1) == nil)
  precondition(
    network.sample(counters: [1: second, 2: second], at: 3)
      == MenuTraffic(received: 250, sent: 30))
  precondition(
    network.sample(counters: [1: third, 2: third], at: 5)
      == MenuTraffic(received: 200, sent: 440))
  precondition(network.sample(counters: [1: first], at: 7) == nil)
  precondition(network.sample(counters: [1: second], at: 7) == nil)
  precondition(network.sample(counters: [:], at: 8) == nil)
  precondition(network.sample(counters: [1: third], at: 9) == nil)
  precondition(network.sample(counters: [1: third], at: 10) == MenuTraffic(received: 0, sent: 0))
  precondition(MenuVitals.rate(0) == "0 B/s")
  precondition(MenuVitals.rate(999).hasSuffix(" B/s"))
  precondition(MenuVitals.rate(1000).hasSuffix(" KB/s"))
  precondition(MenuVitals.rate(1_000_000).hasSuffix(" MB/s"))

  let old = MenuAppSample(id: 4, name: "Example", start: 10, cpuTime: 50, footprint: 100)
  let current = MenuAppSample(id: 4, name: "Example", start: 10, cpuTime: 200, footprint: 50)
  let reused = MenuAppSample(id: 4, name: "Example", start: 11, cpuTime: 300, footprint: 40)
  precondition(current.cpuFraction(since: old, elapsedTicks: 100) == 1.5)
  precondition(current.cpuFraction(since: old, elapsedTicks: 0) == nil)
  precondition(old.cpuFraction(since: current, elapsedTicks: 100) == nil)
  precondition(reused.cpuFraction(since: current, elapsedTicks: 100) == nil)

  precondition(MenuVitals.dailyUpdates(in: "Date\nNote\n3 available before updates · details") == 3)
  precondition(MenuVitals.dailyUpdates(in: "0 available before updates") == 0)
  precondition(MenuVitals.dailyUpdates(in: "-2 available before updates") == nil)
  precondition(MenuVitals.dailyUpdates(in: "Invalid available before updates") == nil)
  let stats = Stats()
  var vitals = MenuVitals()
  for _ in 0..<60 { vitals.collect(stats, first) }
  precondition(vitals.traffic.count == 30 && vitals.memoryLoads.count == 30)
  vitals.collect(stats, nil)
  precondition(vitals.traffic.isEmpty)
}

@MainActor private func menuDeviceTests() {
  let power = MenuAccessory(id: 1, name: "Keys", transport: "Bluetooth Low Energy", level: 55)
  precondition(power?.percent == 55)
  precondition(MenuAccessory(id: 1, name: nil, transport: "USB", level: 50) == nil)
  precondition(MenuAccessory(id: 1, name: nil, transport: "Bluetooth", level: 101) == nil)
  let url = URL(fileURLWithPath: "/Volumes/Example", isDirectory: true)
  precondition(MenuDrive.eligible(url, external: true, local: true))
  precondition(!MenuDrive.eligible(url, external: nil, local: true))
  precondition(!MenuDrive.eligible(url, external: true, local: false))
  precondition(!MenuDrive.eligible(url.appendingPathComponent("file"), external: true, local: true))
  func disk(_ identifier: String?, ejectable: Bool = true) -> MenuDrive {
    MenuDrive(
      url: url, name: "Example", uuid: identifier, ejectable: ejectable, capacity: 8, free: 4)
  }
  precondition(disk("A").canEject(disk("A")))
  precondition(!disk("A").canEject(disk("B")))
  precondition(!disk("A").canEject(disk("A", ejectable: false)))
  precondition(!disk(nil).canEject(disk(nil)))
  let result = MenuSpeed.parse(
    Data(#"{"dl_throughput":123000000,"ul_throughput":4000000,"responsiveness":43}"#.utf8))
  precondition(result?.down == 123 && result?.up == 4 && result?.responsiveness == 43)
  precondition(MenuSpeed.parse(Data(#"{"dl_throughput":1}"#.utf8)) == nil)
  precondition(MenuSpeed.parse(Data(#"{"dl_throughput":-1,"ul_throughput":4}"#.utf8)) == nil)
  let test = SpeedTest()
  test.prepare()
  guard case .confirm = test.state else { fatalError("Missing speed confirmation") }
  test.reset()
  guard case .idle = test.state else { fatalError("Invalid speed reset") }
  var vitals = MenuVitals()
  precondition(MenuHealth(vitals, thermal: .nominal).score == "1/1")
  vitals.disk = Reading(
    id: "Storage", symbol: "internaldrive", tint: .sea, fraction: 0.95,
    note: "Low")
  vitals.loads = Array(repeating: 0.9, count: 5)
  vitals.memory = Reading(
    id: "Memory", symbol: "memorychip", tint: .sea, fraction: 0.2,
    note: "2 GB")
  precondition(MenuHealth(vitals, thermal: .serious).score == "1/4")
  vitals.loads.append(0.1)
  precondition(MenuHealth(vitals, thermal: .nominal).score == "3/4")
}

private func menuHistoryTests() {
  let csv = "time,,bytes_in,bytes_out,\n19:00:00.234,Demo App.42,20,30,\n19:00:00,Foo.4,10,7,\n"
  precondition(MenuHistory.decodeTotals(csv) == [42: 50, 4: 17])
  precondition(MenuHistory.decodeTotals("bad header") == nil)
  let sample = MenuAppSample(id: 42, name: "Demo", start: 10, cpuTime: 50, footprint: 12)
  let next = MenuAppSample(id: 42, name: "Demo", start: 10, cpuTime: 150, footprint: 24, wakeups: 8)
  let replacement = MenuAppSample(id: 42, name: "Other", start: 30, cpuTime: 201, footprint: 32)
  let checks: [(ResourceMetric, Double)] = [
    (.memory, 24), (.processor, 0.5), (.wakeups, 4), (.traffic, 10),
  ]
  for (metric, expected) in checks {
    var history = MenuHistory()
    history.add([sample], metric: metric, totals: [42: 5], now: 10, clock: 10)
    history.add([next], metric: metric, totals: [42: 25], now: 12, clock: 210)
    precondition(history.apps[42]?.current == expected)
    history.add([replacement], metric: metric, totals: [42: 45], now: 13, clock: 310)
    precondition(history.apps[42]?.samples.count == (metric == .memory ? 1 : 0))
    history.add([], metric: metric, now: 14, clock: 410)
    precondition(history.apps.isEmpty)
  }
  var history = MenuHistory()
  for i in 1...45 {
    history.add([sample], metric: .memory, now: Double(i), clock: UInt64(i))
  }
  precondition(history.apps[42]?.samples.count == 30)
}
