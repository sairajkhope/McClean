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
        if let remove {
          try await Task.detached(priority: .utility) { try DockerImages.remove(remove) }.value
          images.removeAll { $0.id == remove }
        } else {
          images = try await Task.detached(priority: .utility) { try DockerImages.list() }.value
        }
        status = "\(images.count) dangling images · layers may be shared"
      } catch {
        status = error.localizedDescription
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

struct ProjectGuide: View {
  private func example(_ icon: String, _ title: String, _ detail: String) -> some View {
    HStack(spacing: 13) {
      Image(systemName: icon).font(.system(size: 17, weight: .medium))
        .frame(width: 34, height: 34).foregroundStyle(Color.sea)
        .background(Color(0xe9f5f3), in: RoundedRectangle(cornerRadius: 9))
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.system(size: 14, weight: .semibold))
        Text(detail).font(.system(size: 13)).foregroundStyle(Color.muted)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer()
    }.padding(.vertical, 8)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 8) {
          Text("Find old build files").font(.system(size: 24, weight: .bold, design: .rounded))
          Text(
            "Scan your projects, then choose what to move to Trash. Nothing is selected automatically."
          )
          .font(.system(size: 14)).lineSpacing(3).foregroundStyle(Color(0x355c60))
          .frame(maxWidth: 375, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        }
        Spacer()
        ZStack {
          Circle().fill(.white.opacity(0.42)).frame(width: 132)
          Image(systemName: "folder.fill").font(.system(size: 86))
            .foregroundStyle(
              LinearGradient(
                colors: [Color(0x31b8aa), Color(0x006a69)], startPoint: .top, endPoint: .bottom)
            )
            .shadow(color: Color.sea.opacity(0.16), radius: 5, y: 5)
          Image(systemName: "chevron.left.forwardslash.chevron.right").font(
            .system(size: 29, weight: .bold)
          )
          .foregroundStyle(.white).offset(y: 7)
          Image(systemName: "sparkle").font(.system(size: 22)).foregroundStyle(Color.sea).offset(
            x: 49, y: -42)
        }.rotationEffect(.degrees(-7)).accessibilityHidden(true)
      }.padding(.horizontal, 26).frame(height: 142)
        .background(
          LinearGradient(
            colors: [Color(0xeaf7f5), Color(0xd5f2e9)], startPoint: .leading, endPoint: .trailing),
          in: RoundedRectangle(cornerRadius: 16))
      Text("What the scan looks for").sectionTitle().padding(.top, 22).padding(.bottom, 7)
      example(
        "shippingbox", "Rust and Swift builds",
        "Cargo recreates target and Swift recreates .build. The next build may take longer.")
      Divider()
      example(
        "square.stack.3d.up", "Web projects",
        "Reinstall node_modules with your package manager. Next.js regenerates .next.")
      Divider()
      example(
        "terminal", "Python environments and bytecode",
        "Keep a dependency list before removing a virtual environment. Python recreates __pycache__."
      )
      Spacer(minLength: 8)
      Label(
        "Stop active builds and check each folder for custom files.", systemImage: "info.circle"
      )
      .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.muted)
    }.padding(.top, 4)
  }
}
