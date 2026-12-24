import Combine
import SwiftUI

extension View {
  func panel() -> some View {
    background(.white, in: RoundedRectangle(cornerRadius: 14))
      .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.divider))
  }
  func heading() -> some View {
    font(.system(size: 29, weight: .bold, design: .rounded)).tracking(-0.6).foregroundStyle(
      Color.ink)
  }
  func sectionTitle() -> some View { font(.system(size: 18, weight: .semibold)).tracking(-0.35) }
}
struct ActionStyle: ButtonStyle {
  @State private var hover = false
  var color = Color.sea
  @Environment(\.isEnabled) var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 14, weight: .semibold))
      .foregroundStyle(.white).padding(.horizontal, 16).padding(.vertical, 10)
      .background(color, in: RoundedRectangle(cornerRadius: 10))
      .brightness(enabled && hover ? -0.045 : 0)
      .opacity(enabled ? configuration.isPressed ? 0.74 : 1 : 0.43)
      .onHover { hover = $0 }
  }
}
struct TileStyle: ButtonStyle {
  @State private var hover = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.panel().overlay(
      RoundedRectangle(cornerRadius: 14).stroke(Color.sea.opacity(hover ? 0.6 : 0))
    )
    .opacity(configuration.isPressed ? 0.65 : 1).onHover { hover = $0 }
  }
}
struct NavItem: View {
  @EnvironmentObject var model: Model
  @State private var hover = false
  let page: Page
  var body: some View {
    let active = model.page == page || (model.page == .smart && page == .home)
    Button {
      model.go(page)
    } label: {
      HStack(spacing: 9) {
        Image(systemName: page.symbol).font(.system(size: 16, weight: .medium)).frame(width: 21)
        Text(page.rawValue).font(.system(size: 14, weight: active ? .semibold : .medium))
          .lineLimit(1).minimumScaleFactor(0.84)
        Spacer(minLength: 0)
      }.padding(.horizontal, 10).frame(height: 28)
        .foregroundStyle(active ? Color.sea : Color(0x455966))
        .background(
          active ? Color(0xcdeee6) : hover ? Color.black.opacity(0.04) : .clear,
          in: RoundedRectangle(cornerRadius: 9)
        ).contentShape(Rectangle())
    }.onHover { hover = $0 }
  }
}
struct Sidebar: View {
  @EnvironmentObject var model: Model
  func section(_ title: String, _ pages: [Page]) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1)
        .foregroundStyle(Color(0x566f79)).padding(.leading, 14).padding(.bottom, 6)
      ForEach(pages) { NavItem(page: $0) }
    }.padding(.top, 10)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Mark()
        Text("McClean").font(.system(size: 22, weight: .bold)).tracking(-0.7)
      }.padding(.leading, 10).padding(.bottom, 14)
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: 0) {
          NavItem(page: .home)
          section("Clean up", [.developer, .cleanup, .large, .duplicates, .cloud, .remote])
          section("Manage", [.malware, .privacy, .apps, .updates])
          section("Utilities", [.history, .space, .battery, .startup, .monitor])
        }
      }
      Spacer()
      Button {
        model.showAbout = true
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "info.circle").font(.system(size: 16))
          Text("About McClean")
        }.padding(13)
      }.foregroundStyle(Color.muted)
    }.padding(.horizontal, 13).padding(.top, 44).padding(.bottom, 10).frame(width: 234)
      .background(Color(0xf1f6f6)).overlay(alignment: .trailing) {
        Rectangle().fill(Color.divider).frame(width: 1)
      }
  }
}
struct Content: View {
  @ObservedObject var model: Model
  @AppStorage("companion") var companion = false
  @Environment(\.scenePhase) var phase
  @StateObject var account = RemoteModel()
  @ObservedObject var guardModel: GuardModel
  @ObservedObject var updates: UpdateModel
  @StateObject var protection = Protection()
  @StateObject var stats = Stats()
  var interval: Int {
    guard phase == .active else { return 0 }
    return model.page == .monitor ? 2 : model.page == .home ? 12 : 0
  }
  var body: some View {
    HStack(spacing: 0) {
      Sidebar()
      Group {
        switch model.page {
        case .history: HistoryView()
        case .battery: BatteryView()
        case .privacy: PrivacyView()
        case .home: Dashboard()
        case .monitor: Monitor()
        case .remote: RemoteView()
        case .updates: UpdateView()
        default: Results()
        }
      }.padding(.horizontal, 34).padding(.top, 44).padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }.frame(minWidth: 990, minHeight: 672).background(.white)
      .foregroundStyle(Color.ink).buttonStyle(.plain).tint(.sea)
      .disabled(model.working)
      .overlay {
        if model.working {
          ProgressView(
            model.evicting
              ? "Checking iCloud sync and removing downloads…"
              : "Checking files and moving to Trash…"
          ).padding(30).panel().shadow(radius: 10)
        }
      }
      .onDisappear {
        if companion && !model.working && !model.confirm { model.clear() }
      }
      .task(id: interval) {
        let seconds = interval
        guard seconds > 0 else { return }
        stats.reset()
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(stats.samples.isEmpty ? 1 : seconds)) } catch {
            return
          }
          stats.refresh()
        }
      }
      .sheet(isPresented: $model.confirm) { Confirmation().environmentObject(model) }
      .sheet(isPresented: $model.showAbout) {
        VStack(spacing: 15) {
          Mark()
          Text("McClean 0.4.2").sectionTitle()
          Text(
            "An open-source Mac cleaner built with Rust and SwiftUI.\nFile scans run locally. Updates use package and vendor feeds.\n\nMIT License · Independent of MacPaw."
          ).multilineTextAlignment(.center)
          Toggle("Keep McClean in the menu bar", isOn: $companion).toggleStyle(.switch)
          Button("Done") { model.showAbout = false }.keyboardShortcut(.defaultAction)
        }.padding(32).preferredColorScheme(.light)
      }
      .alert(item: $model.notice) { n in
        Alert(title: Text(n.title), message: Text(n.body), dismissButton: .default(Text("OK")))
      }
      .environmentObject(model).environmentObject(stats).environmentObject(updates)
      .environmentObject(protection)
      .overlay(alignment: .bottomTrailing) {
        if let report = protection.matches {
          HStack {
            Image(systemName: "exclamationmark.shield").foregroundStyle(Color.orange)
            Text("Downloads · \(report.items.count) possible threats")
            Button("Review") {
              model.clear()
              model.go(.malware)
              model.folder = home.appendingPathComponent("Downloads")
              model.report = report
              protection.matches = nil
            }.buttonStyle(ActionStyle()).disabled(model.working || model.confirm)
          }.padding().panel().shadow(radius: 6).padding()
        }
      }
      .overlay(alignment: .bottomLeading) { GuardBanner() }
      .environmentObject(guardModel).environmentObject(account)
      .preferredColorScheme(.light).ignoresSafeArea()
  }
}
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    !UserDefaults.standard.bool(forKey: "companion")
  }
}
#if !TESTING
  @main struct McClean: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @AppStorage("companion") var companion = false
    @StateObject var model = Model()
    @StateObject var guardModel = GuardModel()
    @StateObject var updates = UpdateModel()
    var body: some Scene {
      Window("McClean", id: "main") {
        Content(model: model, guardModel: guardModel, updates: updates)
      }
      .windowStyle(.hiddenTitleBar)
      .defaultSize(width: 1080, height: 720)
      .windowResizability(.contentMinSize)
      .commands {
        CommandGroup(after: .appSettings) { Toggle("Show McClean in Menu Bar", isOn: $companion) }
      }
      MenuBarExtra("McClean", systemImage: "sparkles", isInserted: $companion) {
        Companion(model: model, monitor: guardModel, updates: updates)
      }.menuBarExtraStyle(.window)
    }
  }

#endif
