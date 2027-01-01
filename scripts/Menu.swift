import SwiftUI

// The status item needs only AppKit. Build the existing SwiftUI companion
// on first click and drop its view models when the popover closes.
@main @MainActor final class MenuHost: NSObject, NSApplicationDelegate, NSPopoverDelegate {
  private var item: NSStatusItem?
  private var popover: NSPopover?
  private let mainBundle = Bundle.main.bundleURL.deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
  private let args = CommandLine.arguments
  private var standaloneTest: Bool { args.dropFirst().first == "--fixture" }
  static func main() {
    let app = NSApplication.shared
    let delegate = MenuHost()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    if !standaloneTest {
      NSWorkspace.shared.notificationCenter.addObserver(
        self, selector: #selector(didLaunch(_:)),
        name: NSWorkspace.didLaunchApplicationNotification, object: nil)
      // Cover a Finder reopen between the handoff and observer registration.
      let parent = args.count == 3 ? Int32(args[2]) : nil
      if NSRunningApplication.runningApplications(withBundleIdentifier: "org.mcclean.desktop")
        .contains(where: { $0.processIdentifier != parent && $0.bundleURL?.path == mainBundle.path }
        )
      {
        NSApp.terminate(nil)
        return
      }
    }
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    status.button?.image = Brand.menuBarImage
    status.button?.setAccessibilityLabel(Brand.name)
    status.button?.target = self
    status.button?.action = #selector(toggle)
    item = status
  }

  @objc private func didLaunch(_ notification: Notification) {
    guard
      let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
      app.bundleURL?.path == mainBundle.path
    else { return }
    NSApp.terminate(nil)
  }

  @objc private func toggle() {
    if let popover {
      popover.performClose(nil)
      return
    }
    guard let button = item?.button else { return }
    let model = Model()
    model.page = args.dropFirst().first.flatMap(Page.init(rawValue:)) ?? .home
    let popover = NSPopover()
    popover.behavior = .transient
    popover.delegate = self
    let companion = Companion(
      model: model, monitor: GuardModel(), updates: UpdateModel(),
      launch: { [weak self] route in self?.open(route) })
    let host = NSHostingController(rootView: companion.fixedSize())
    host.sizingOptions = [.preferredContentSize, .intrinsicContentSize]
    popover.contentViewController = host
    popover.contentSize = host.view.fittingSize
    popover.animates = false
    self.popover = popover
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
  }

  func popoverDidClose(_ notification: Notification) {
    popover = nil
  }

  private func open(_ route: MenuDestination) {
    popover?.performClose(nil)
    guard !standaloneTest else { return }
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = route.arguments
    NSWorkspace.shared.openApplication(at: mainBundle, configuration: config) { app, error in
      DispatchQueue.main.async {
        if let error {
          NSAlert(error: error).runModal()
        } else if app != nil {
          NSApp.terminate(nil)
        }
      }
    }
  }
}
