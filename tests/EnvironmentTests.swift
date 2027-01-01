import Foundation

@MainActor func environmentTests() async throws {
  typealias Inventory = EnvironmentInventory
  let fm = FileManager.default
  let temp = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("build/tests")
    .appendingPathComponent("Runtime-fixture-" + UUID().uuidString)
  try fm.createDirectory(at: temp, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: temp) }
  let base = URL(fileURLWithPath: Background.physicalPath(temp)!, isDirectory: true)
  func file(_ path: String, _ bytes: Data) throws -> URL {
    let url = base.appendingPathComponent(path)
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bytes.write(to: url)
    return url
  }

  let sample = Data("local fixture".utf8)
  for path in [
    ".rustup/toolchains/stable/bin/rustc", ".pyenv/versions/3.13/bin/python",
    ".virtualenvs/local/pyvenv.cfg", ".nvm/versions/node/v22/bin/node",
  ] {
    _ = try file(path, sample)
  }
  try fm.createSymbolicLink(
    at: base.appendingPathComponent(".rustup/toolchains/linked"),
    withDestinationURL: base.appendingPathComponent(".rustup/toolchains/stable"))
  let runtime = try await Inventory.scan(.runtimes, base: base, system: base)
  precondition(runtime.entries.count == 4 && runtime.skipped == 1)
  precondition(runtime.entries.allSatisfy { $0.bytes == sample.count })
  precondition(runtime.entries.contains { $0.provider == .rust && $0.name == "stable" })

  let plist = try PropertyListSerialization.data(
    fromPropertyList: ["name": "Sim One"], format: .binary, options: 0)
  _ = try file(
    "Library/Developer/CoreSimulator/Devices/" + UUID().uuidString + "/device.plist", plist)
  _ = try file("Library/Developer/CommandLineTools/SDKs/Current.sdk/include/z.h", sample)
  _ = try file(".android/avd/Example.avd/config.ini", sample)
  let devices = try await Inventory.scan(.devices, base: base, system: base)
  precondition(devices.entries.count == 3 && devices.entries.contains { $0.name == "Sim One" })

  let digest = String(repeating: "a", count: 64)
  let payload = Data(repeating: 65, count: 65_536)
  _ = try file(".ollama/models/blobs/sha256-" + digest, payload)
  for tag in ["tag1", "tag2"] {
    let layer = ["mediaType": "application/vnd.ollama.image.model", "digest": "sha256:" + digest]
    _ = try file(
      ".ollama/models/manifests/host/local/Example/" + tag,
      JSONSerialization.data(withJSONObject: ["layers": [layer]]))
  }
  _ = try file(
    ".ollama/models/manifests/host/local/Invalid/bad",
    Data(
      #"{"layers":[{"mediaType":"application/vnd.ollama.image.model","digest":"sha256:../../escape"}]}"#
        .utf8))
  let huggingFace = try file(
    ".cache/huggingface/hub/models--local--Example/blobs/" + digest, payload)
  let dir = ".lmstudio/models/local/Example/"
  var mismatch = payload
  mismatch[12_000] = 0  // Outside every sample
  _ = try file(dir + "diff.gguf", mismatch)
  let studio = try file(dir + "example.gguf", payload)
  _ = try file(dir + "example.safetensors", sample)
  try fm.linkItem(at: studio, to: base.appendingPathComponent(dir + "hardlink.gguf"))
  try fm.createSymbolicLink(
    at: base.appendingPathComponent(dir + "link.gguf"), withDestinationURL: huggingFace)

  var models = try await Inventory.scan(.models, base: base, system: base)
  precondition(models.entries.count == 5 && models.skipped == 2)
  precondition(models.entries.first { $0.provider == .ollama }?.name.contains("2 tags") == true)
  precondition(models.matching == 4 && models.entries.allSatisfy { !$0.verified })
  var stale = models
  try Inventory.match(&models, full: true)
  precondition(models.matching == 3 && models.entries.filter(\.verified).count == 3)
  precondition(models.entries.first { $0.name == "diff.gguf" }?.group == nil)
  try fm.removeItem(at: huggingFace)
  try fm.createSymbolicLink(at: huggingFace, withDestinationURL: studio)
  try Inventory.match(&stale, full: true)
  precondition(stale.matching == 2 && stale.skipped == 3)
  let unchanged = try Data(contentsOf: studio)
  precondition(unchanged == payload)

  let job = Task { try await Inventory.scan(.models, base: base, system: base) }
  job.cancel()
  do {
    _ = try await job.value
    preconditionFailure("Cancelled environment scan ran to completion")
  } catch is CancellationError {}
  print(
    "Environment checks passed for runtimes, SDKs, virtual devices, shared layers, candidate verification and changed files."
  )
}
