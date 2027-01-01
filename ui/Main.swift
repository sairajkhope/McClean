import Combine
import SwiftUI

extension View {
  func panel() -> some View {
    background(Color.surface, in: RoundedRectangle(cornerRadius: 16))
      .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.divider.opacity(0.8)))
  }
  func heading() -> some View {
    font(.system(size: 29, weight: .semibold)).tracking(-1).foregroundStyle(Color.ink)
  }
  func sectionTitle() -> some View {
    font(.system(size: 17, weight: .semibold)).tracking(-0.4)
  }
}
struct ActionStyle: ButtonStyle {
  @State private var hover = false
  @Environment(\.isEnabled) var enabled
  @Environment(\.isFocused) var focused
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  var color = Color.citron
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .semibold))
      .foregroundStyle(color == Color.citron ? Color.ink : .white)
      .padding(.horizontal, 17).padding(.vertical, 11)
      .background(color, in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.ink.opacity(focused ? 0.7 : 0)))
      .brightness(enabled && hover ? -0.035 : 0)
      .opacity(enabled ? configuration.isPressed ? 0.8 : 1 : 0.43)
      .scaleEffect(configuration.isPressed && enabled ? 0.98 : 1)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hover)
      .onHover { hover = $0 }
  }
}
struct TileStyle: ButtonStyle {
  @State private var hover = false
  @Environment(\.isFocused) var focused
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .background(hover ? Color.wash : .clear, in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.sea.opacity(focused ? 0.7 : 0)))
      .opacity(configuration.isPressed ? 0.65 : 1)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hover)
      .onHover { hover = $0 }
  }
}
struct NavItem: View {
  @EnvironmentObject var model: Model
  @State private var hover = false
  @FocusState private var focused: Bool
  let page: Page
  var body: some View {
    let active = model.page == page || (model.page == .smart && page == .home)
    Button {
      model.go(page)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: page.symbol).font(.system(size: 14, weight: .medium))
          .foregroundStyle(active ? Color.citron : Color.muted).frame(width: 20)
        Text(page.rawValue).font(.system(size: 12.5, weight: active ? .semibold : .medium))
          .lineLimit(1).minimumScaleFactor(0.88)
        Spacer(minLength: 0)
        if active { Circle().fill(Color.citron).frame(width: 4, height: 4) }
      }.padding(.horizontal, 12).frame(height: 28)
        .foregroundStyle(active ? .white : Color.ink.opacity(0.83))
        .background(
          active ? Color.ink : hover ? Color.divider.opacity(0.65) : .clear,
          in: RoundedRectangle(cornerRadius: 9)
        )
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.sea.opacity(focused ? 0.8 : 0)))
        .contentShape(Rectangle())
    }.focused($focused).onHover { hover = $0 }
      .accessibilityAddTraits(active ? .isSelected : [])
  }
}
struct Sidebar: View {
  @EnvironmentObject var model: Model
  func section(_ title: String, _ pages: [Page], compact: Bool) -> some View {
    VStack(alignment: .leading, spacing: compact ? 0 : 1) {
      Text(title).font(.system(size: 10.5, weight: .medium))
        .foregroundStyle(Color.muted).padding(.leading, 12).padding(.bottom, 5)
      ForEach(pages) { NavItem(page: $0) }
    }.padding(.top, compact ? 7 : 12)
  }
  var body: some View {
    GeometryReader { geometry in
      let compact = geometry.size.height < 750
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 4) {
          Wordmark()
          Spacer(minLength: 0)
          Button { model.showTools = true } label: {
            Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium))
              .frame(width: 30, height: 30).foregroundStyle(Color.sea)
              .background(Color.surface, in: RoundedRectangle(cornerRadius: 9))
          }.keyboardShortcut("k", modifiers: .command).help("Find a tool (⌘K)")
            .accessibilityLabel("Find a tool")
            .sheet(isPresented: $model.showTools) { ToolSearch().environmentObject(model) }
        }.padding(.leading, 10).padding(.trailing, 6).padding(.bottom, compact ? 12 : 20)
        ScrollView(.vertical) {
          VStack(alignment: .leading, spacing: 0) {
            NavItem(page: .home)
            section(
              "Clean up", [.developer, .cleanup, .large, .duplicates, .cloud, .remote],
              compact: compact)
            section("Manage", [.malware, .privacy, .apps, .updates], compact: compact)
            section("Your Mac", [.history, .space, .battery, .startup, .monitor], compact: compact)
          }
        }
        Spacer(minLength: 10)
        Divider().overlay(Color.divider).padding(.horizontal, 10)
        Button {
          model.showAbout = true
        } label: {
          HStack(spacing: 9) {
            Image(systemName: "info.circle").font(.system(size: 14))
            Text("About Lightning McClean").font(.system(size: 11.5, weight: .medium))
            Spacer(minLength: 0)
          }.foregroundStyle(Color.muted).padding(.horizontal, 12).padding(.top, 15)
            .padding(.bottom, 8).contentShape(Rectangle())
        }.help("About Lightning McClean")
      }.padding(.horizontal, 14).padding(.top, 44).padding(.bottom, 12)
    }.frame(width: 234)
      .background(Color(0xeff1e9)).overlay(alignment: .trailing) {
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
        case .smart: SmartScreen()
        case .monitor: Monitor()
        case .remote: RemoteView()
        case .updates: UpdateView()
        default: Results().id(model.page)
        }
      }.padding(.horizontal, 30).padding(.top, 43).padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }.frame(minWidth: 990, minHeight: 700).background(Color.paper)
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
      .onAppear { MenuSession.shared.attach(model, guardModel, updates, account, protection) }
      .onDisappear {
        if companion && !model.working && !model.confirm { model.clear() }
      }
      .task(id: interval) {
        let seconds = interval
        guard seconds > 0 else { return }
        stats.reset()
        var delay = 1
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(delay)) } catch {
            return
          }
          stats.refresh()
          delay = seconds
        }
      }
      .sheet(isPresented: $model.confirm) { Confirmation().environmentObject(model) }
      .sheet(isPresented: $model.showAbout) {
        VStack(spacing: 15) {
          Wordmark()
          Text("A lighter Mac. A little more possibility.").sectionTitle()
          Text(
            "Version "
              + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.7.0")
          )
          .font(.system(size: 12)).foregroundStyle(Color.muted)
          Text(
            "An open-source Mac cleaner built with Rust and SwiftUI.\nFile scans run locally. Updates use package and vendor feeds.\n\nMIT License · Independent of MacPaw."
          ).multilineTextAlignment(.center)
          Toggle("Keep Lightning McClean in the menu bar", isOn: $companion).toggleStyle(.switch)
          Button("Done") { model.showAbout = false }.keyboardShortcut(.defaultAction)
        }.padding(32).sheetSurface()
      }
      .alert(item: $model.notice) { n in
        Alert(title: Text(n.title), message: Text(n.body), dismissButton: .default(Text("OK")))
      }
      .environmentObject(model).environmentObject(stats).environmentObject(updates)
      .environmentObject(protection)
      .onChange(of: guardModel.enabled) { _, enabled in
        if enabled && protection.watching { protection.toggle(false) }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        HStack(spacing: 0) {
          GuardBanner()
          if let report = protection.matches {
            HStack {
              Image(systemName: "exclamationmark.shield").foregroundStyle(Color.caution)
              Text("Downloads · \(report.items.count) possible threats")
              Button("Review") {
                model.clear()
                model.go(.malware)
                model.folder = home.appendingPathComponent("Downloads")
                model.report = report
                protection.matches = nil
              }.buttonStyle(ActionStyle()).disabled(model.working || model.confirm)
            }.padding()
          }
        }
        .frame(maxWidth: .infinity).background(Color.wash)
      }
      .environmentObject(guardModel).environmentObject(account)
      .preferredColorScheme(.light).ignoresSafeArea()
  }
}
final class Delegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    if !UserDefaults.standard.bool(forKey: "companion") { return true }
    return MenuSession.shared.startCompanion()
  }
}
#if !TESTING && !MENU_HOST
  @main struct LightningMcClean: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @AppStorage("companion") var companion = false
    @StateObject var model = Model()
    @StateObject var guardModel = GuardModel()
    @StateObject var updates = UpdateModel()
    var body: some Scene {
      Window(Brand.name, id: "main") {
        Content(model: model, guardModel: guardModel, updates: updates)
      }
      .windowStyle(.hiddenTitleBar)
      .defaultSize(width: 1120, height: 780)
      .windowResizability(.contentMinSize)
      .commands {
        CommandGroup(after: .appSettings) {
          Toggle("Show Lightning McClean in Menu Bar", isOn: $companion)
        }
      }
      MenuBarExtra(isInserted: $companion) {
        Companion(model: model, monitor: guardModel, updates: updates)
      } label: {
        Image(nsImage: Brand.menuBarImage).accessibilityLabel(Brand.name)
      }.menuBarExtraStyle(.window)
    }
  }

#endif
