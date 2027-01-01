import AppKit

// Only a destination crosses the process boundary. Never forward file paths,
// provider credentials, install requests or selections to the menu host.
struct MenuDestination: Equatable {
  enum Detail: String { case page, matches, daily }
  let page: Page
  let detail: Detail
  init(_ page: Page, _ detail: Detail = .page) {
    self.page = page
    self.detail = detail
  }
  init?(arguments: [String]) {
    guard arguments.count == 4, arguments[1] == "--companion-open",
      let page = Page(rawValue: arguments[2]), let detail = Detail(rawValue: arguments[3]),
      detail == .page || (detail == .matches && page == .malware)
        || (detail == .daily && page == .updates)
    else { return nil }
    self.init(page, detail)
  }
  var arguments: [String] { ["--companion-open", page.rawValue, detail.rawValue] }
}

@MainActor final class MenuSession {
  static let shared = MenuSession()
  weak var model: Model?
  weak var guardModel: GuardModel?
  weak var updates: UpdateModel?
  weak var account: RemoteModel?
  weak var protection: Protection?
  var operations = 0
  private var destination = MenuDestination(arguments: CommandLine.arguments)

  func attach(
    _ model: Model, _ guardModel: GuardModel, _ updates: UpdateModel,
    _ account: RemoteModel, _ protection: Protection
  ) {
    self.model = model
    self.guardModel = guardModel
    self.updates = updates
    model.updateService = updates
    self.account = account
    self.protection = protection
    if let route = destination {
      destination = nil
      model.go(route.page)
      if route.detail == .daily { updates.action("Daily report") }
      if route.detail == .matches && !guardModel.findings.isEmpty { guardModel.show = true }
    }
  }

  var canHandoff: Bool {
    guard let model, let guardModel, let updates, let account, let protection else { return false }
    return operations == 0 && !model.working && !model.confirm && !model.showExclusions
      && !model.showTools && !guardModel.changing
      && !guardModel.show && !updates.busy && !updates.saving && !updates.showSchedule
      && !updates.confirmInstall && updates.report.isEmpty && updates.selected.isEmpty
      && !updates.checked
      && !account.busy && !account.loaded && account.selection.isEmpty && account.prompt.isEmpty
      && !protection.watching && protection.matches == nil
  }

  func startCompanion() -> Bool {
    guard canHandoff, let model else { return false }
    let root = Bundle.main.bundleURL.appendingPathComponent("Contents")
    let process = Process()
    process.executableURL = root.appendingPathComponent(
      "Helpers/LightningMenu.app/Contents/MacOS/LightningMenu")
    process.arguments = [model.page.rawValue, String(getpid())]
    do {
      try process.run()
      return true
    } catch {
      // Keep the in-process menu if the auxiliary executable is missing.
      return false
    }
  }
}
