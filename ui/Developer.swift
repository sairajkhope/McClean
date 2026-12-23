import SwiftUI

enum DockerImages {
  struct ImageInfo: Identifiable, Sendable {
    let id, size, age: String
  }
  static func execute(_ args: [String]) throws -> Data {
    guard
      let bin = [
        "/usr/local/bin/docker", "/opt/homebrew/bin/docker",
        "/Applications/Docker.app/Contents/Resources/bin/docker",
      ].first(where: FileManager.default.isExecutableFile),
      let socket = [home.path + "/.docker/run/docker.sock", "/var/run/docker.sock"].first(
        where: FileManager.default.fileExists)
    else { throw ToolError("Start Docker Desktop to check the local image store.") }
    let result = try Tool.command(
      bin, ["--host", "unix://" + socket, "image"] + args, brew: true, timeout: 30)
    guard result.0 == 0 else {
      throw ToolError("Docker couldn’t complete the request. Check the local engine and refresh.")
    }
    return result.1
  }
  static func parse(_ data: Data) -> [ImageInfo] {
    var seen = Set<String>()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap {
      let f = $0.split(separator: "\t").map(String.init)
      guard f.count == 3, f[0].wholeMatch(of: #/sha256:[a-f0-9]{64}/#) != nil,
        seen.insert(f[0]).inserted
      else { return nil }
      return ImageInfo(id: f[0], size: f[1], age: f[2])
    }
  }
  static func list() throws -> [ImageInfo] {
    parse(
      try execute([
        "ls", "--filter", "dangling=true", "--no-trunc", "--format",
        "{{.ID}}\t{{.Size}}\t{{.CreatedSince}}",
      ]))
  }
  static func remove(_ id: String) throws {
    guard try list().contains(where: { $0.id == id }) else {
      throw ToolError("Image changed. Refresh before removing it.")
    }
    _ = try execute(["rm", "--no-prune", id])
  }
}

struct DockerView: View {
  @State private var images = [DockerImages.ImageInfo]()
  @State private var pending: DockerImages.ImageInfo?
  @State private var busy = false
  @State private var status = "Check the local Docker engine for dangling images."
  func refresh(_ remove: String? = nil) {
    busy = true
    Task {
      do {
        images = try await Task.detached(priority: .utility) {
          if let remove { try DockerImages.remove(remove) }
          return try DockerImages.list()
        }.value
        status = "\(images.count) dangling images · layers may be shared"
      } catch {
        status = error.localizedDescription
        images = []
      }
      busy = false
    }
  }
  var body: some View {
    HStack {
      Text(status).foregroundStyle(Color.muted)
      Spacer()
      if busy { ProgressView().controlSize(.small) }
      Button("Check Docker") { refresh() }.buttonStyle(.bordered).disabled(busy)
    }
    ScrollView {
      LazyVStack {
        ForEach(images) { image in
          HStack {
            Text(image.id.prefix(19)).monospaced().help(image.id)
            Spacer()
            Text(image.age).foregroundStyle(Color.muted)
            Text(image.size).frame(width: 90)
            Button("Remove…") { pending = image }.buttonStyle(.bordered).disabled(busy)
          }.padding()
          Divider()
        }
      }
    }.panel()
      .alert(item: $pending) { image in
        Alert(
          title: Text("Permanently remove this Docker image?"),
          message: Text("\(image.id)\nThis bypasses Trash. You may need to rebuild the image."),
          primaryButton: .destructive(Text("Remove")) { refresh(image.id) },
          secondaryButton: .cancel())
      }
  }
}
