import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private enum Disclaimer {
    static let acceptanceKey = "acceptedDisclaimerVersion"
    static let currentVersion = 2
    static let title = "Use Unshiftee at Your Own Risk"
    static let summary = """
      Unshiftee removes the Shiftee Desktop login item and can force-terminate its process. On managed Macs, termination pauses Shiftee relaunch and reinstallation until you choose Restore Shiftee Management. You can save your administrator password in Keychain to authorize this without a prompt. The pause persists after quitting or restarting.

      You must follow applicable law, workplace rules, overtime approval and reporting requirements, security policies, and employment agreements. Use Unshiftee only on devices and accounts you have authority to control.

      You choose whether to use Unshiftee and bear responsibility for that choice and its consequences. The software comes “as is,” without warranties. To the maximum extent permitted by law, the author and contributors disclaim liability for claims, loss, damage, employment action, lost data, or other consequences connected with its use.

      This notice does not provide legal advice.
      """
  }

  private enum CheckInterval: Int, CaseIterable {
    case off = 0
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case thirtyMinutes = 1_800
    case oneHour = 3_600

    static let defaultsKey = "checkIntervalSeconds"

    static var saved: CheckInterval {
      let defaults = UserDefaults.standard
      guard defaults.object(forKey: defaultsKey) != nil else { return .off }

      let seconds = defaults.integer(forKey: defaultsKey)
      return CheckInterval(rawValue: seconds) ?? .off
    }

    var title: String {
      switch self {
      case .off:
        return "Off"
      case .fiveMinutes:
        return "Every 5 Minutes"
      case .fifteenMinutes:
        return "Every 15 Minutes"
      case .thirtyMinutes:
        return "Every 30 Minutes"
      case .oneHour:
        return "Every Hour"
      }
    }

    var seconds: Int? {
      self == .off ? nil : rawValue
    }
  }

  private var checkInterval = CheckInterval.saved
  private lazy var monitor = LoginItemMonitor(
    interval: .seconds(checkInterval.seconds ?? CheckInterval.fiveMinutes.rawValue)
  )
  private let hotKeyManager = HotKeyManager()
  private let credentials = AdministratorCredentials()
  private lazy var keepAlive = KeepAliveController { [credentials] command in
    let password = try credentials.load(allowInteraction: false)
    return try SudoRunner.execute(command, password: password)
  }
  private let managementQueue = DispatchQueue(label: "io.jakeho.unshiftee.management", qos: .userInitiated)
  private var isUpdatingKeepAlive = false
  private let timeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateStyle = .none
    formatter.timeStyle = .medium
    return formatter
  }()

  private var statusItem: NSStatusItem?
  private var statusMenuItem: NSMenuItem?
  private var launchAtLoginMenuItem: NSMenuItem?
  private var savePasswordMenuItem: NSMenuItem?
  private var removePasswordMenuItem: NSMenuItem?
  private var restoreKeepAliveMenuItem: NSMenuItem?
  private var checkIntervalMenuItems: [CheckInterval: NSMenuItem] = [:]

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    configureMainMenu()
    configureStatusItem()

    guard requireDisclaimerAcceptance() else {
      NSApp.terminate(nil)
      return
    }

    monitor.setResultHandler { [weak self] result in
      DispatchQueue.main.async {
        self?.handleMonitorResult(result)
      }
    }

    do {
      try hotKeyManager.register { [weak self] in
        self?.terminateShiftee()
      }
    } catch {
      setStatus("Hot key unavailable: \(error.localizedDescription)")
    }

    if checkInterval == .off {
      setStatus("Automatic checks are off")
    } else {
      monitor.start()
    }
  }

  func applicationWillTerminate(_ notification: Notification) {
    monitor.stop()
  }

  func menuWillOpen(_ menu: NSMenu) {
    refreshLaunchAtLoginItem()
    refreshKeepAliveItem()
  }

  private func configureMainMenu() {
    let mainMenu = NSMenu()
    let applicationMenuItem = NSMenuItem()
    let applicationMenu = NSMenu()

    let aboutItem = NSMenuItem(
      title: "About Unshiftee",
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: ""
    )
    aboutItem.target = NSApp
    applicationMenu.addItem(aboutItem)
    applicationMenu.addItem(.separator())

    let quitItem = NSMenuItem(
      title: "Quit Unshiftee",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    )
    quitItem.target = NSApp
    applicationMenu.addItem(quitItem)

    applicationMenuItem.submenu = applicationMenu
    mainMenu.addItem(applicationMenuItem)
    NSApp.mainMenu = mainMenu
  }

  private func configureStatusItem() {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    if let button = statusItem.button {
      button.image = NSImage(
        systemSymbolName: "eye.slash",
        accessibilityDescription: "Unshiftee"
      )
      button.toolTip = "Unshiftee"
    }

    let menu = NSMenu()
    menu.delegate = self

    let headingItem = NSMenuItem(title: "Unshiftee", action: nil, keyEquivalent: "")
    headingItem.isEnabled = false
    menu.addItem(headingItem)

    let statusMenuItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
    statusMenuItem.isEnabled = false
    menu.addItem(statusMenuItem)
    menu.addItem(.separator())

    let checkItem = NSMenuItem(
      title: "Check Login Item Now",
      action: #selector(checkLoginItemNow),
      keyEquivalent: ""
    )
    checkItem.target = self
    menu.addItem(checkItem)

    let automaticChecksItem = NSMenuItem(
      title: "Automatic Checks",
      action: nil,
      keyEquivalent: ""
    )
    let automaticChecksMenu = NSMenu()
    for interval in CheckInterval.allCases {
      let item = NSMenuItem(
        title: interval.title,
        action: #selector(setCheckInterval(_:)),
        keyEquivalent: ""
      )
      item.target = self
      item.tag = interval.rawValue
      automaticChecksMenu.addItem(item)
      checkIntervalMenuItems[interval] = item
    }
    automaticChecksItem.submenu = automaticChecksMenu
    menu.addItem(automaticChecksItem)
    menu.addItem(.separator())

    let savePasswordItem = NSMenuItem(
      title: "Save Administrator Password…",
      action: #selector(saveAdministratorPassword),
      keyEquivalent: ""
    )
    savePasswordItem.target = self
    menu.addItem(savePasswordItem)
    savePasswordMenuItem = savePasswordItem

    let removePasswordItem = NSMenuItem(
      title: "Remove Saved Password",
      action: #selector(removeAdministratorPassword),
      keyEquivalent: ""
    )
    removePasswordItem.target = self
    menu.addItem(removePasswordItem)
    removePasswordMenuItem = removePasswordItem
    menu.addItem(.separator())

    let terminateItem = NSMenuItem(
      title: "Terminate Shiftee Now",
      action: #selector(terminateShiftee),
      keyEquivalent: ""
    )
    terminateItem.target = self
    menu.addItem(terminateItem)

    let restoreItem = NSMenuItem(
      title: "Restore Shiftee Management",
      action: #selector(restoreShifteeManagement),
      keyEquivalent: ""
    )
    restoreItem.target = self
    menu.addItem(restoreItem)
    restoreKeepAliveMenuItem = restoreItem

    let shortcutItem = NSMenuItem(
      title: "Shortcut: ⌃⌥⌘S",
      action: nil,
      keyEquivalent: ""
    )
    shortcutItem.isEnabled = false
    menu.addItem(shortcutItem)
    menu.addItem(.separator())

    let launchAtLoginItem = NSMenuItem(
      title: "Launch at Login",
      action: #selector(toggleLaunchAtLogin),
      keyEquivalent: ""
    )
    launchAtLoginItem.target = self
    menu.addItem(launchAtLoginItem)

    let aboutItem = NSMenuItem(
      title: "About Unshiftee",
      action: #selector(showAbout),
      keyEquivalent: ""
    )
    aboutItem.target = self
    menu.addItem(aboutItem)

    let disclaimerItem = NSMenuItem(
      title: "Disclaimer…",
      action: #selector(showDisclaimer),
      keyEquivalent: ""
    )
    disclaimerItem.target = self
    menu.addItem(disclaimerItem)
    menu.addItem(.separator())

    let quitItem = NSMenuItem(
      title: "Quit Unshiftee",
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q"
    )
    quitItem.target = NSApp
    menu.addItem(quitItem)

    statusItem.menu = menu
    self.statusItem = statusItem
    self.statusMenuItem = statusMenuItem
    self.launchAtLoginMenuItem = launchAtLoginItem
    refreshCheckIntervalItems()
    refreshLaunchAtLoginItem()
  }

  @objc private func checkLoginItemNow() {
    setStatus("Checking…")
    monitor.checkNow()
  }

  @objc private func setCheckInterval(_ sender: NSMenuItem) {
    guard let interval = CheckInterval(rawValue: sender.tag) else { return }

    let automaticChecksWereOff = checkInterval == .off
    checkInterval = interval
    UserDefaults.standard.set(interval.rawValue, forKey: CheckInterval.defaultsKey)

    if let seconds = interval.seconds {
      monitor.setInterval(.seconds(seconds))
      if automaticChecksWereOff {
        monitor.start()
      }
      setStatus("Checking \(interval.title.lowercased())")
    } else {
      monitor.stop()
      setStatus("Automatic checks are off")
    }

    refreshCheckIntervalItems()
  }

  @objc private func terminateShiftee() {
    guard !isUpdatingKeepAlive else { return }
    isUpdatingKeepAlive = true
    setStatus("Preparing Shiftee termination…")
    refreshKeepAliveItem()

    // Keychain and sudo must never open a prompt while Shiftee is blocking input.
    managementQueue.async { [weak self] in
      guard let self else { return }
      do {
        _ = try self.keepAlive.pauseIfNeeded()
        DispatchQueue.main.async {
          let result = ShifteeController.forceTerminate()
          if result.running == 0 {
            self.setStatus("Shiftee is not running")
          } else if result.requested < result.running {
            self.setStatus("Could not request Shiftee termination")
          } else {
            self.setStatus("Requested Shiftee termination")
          }
          self.isUpdatingKeepAlive = false
          self.refreshKeepAliveItem()
        }
      } catch {
        DispatchQueue.main.async {
          self.setStatus("Could not pause Shiftee management: \(error.localizedDescription)")
          self.isUpdatingKeepAlive = false
          self.refreshKeepAliveItem()
        }
      }
    }
  }

  @objc private func saveAdministratorPassword() {
    guard !isUpdatingKeepAlive else { return }
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = "Save Administrator Password"
    alert.informativeText = "Your password is saved in macOS Keychain and used to pause or restore Shiftee management. Saving it does not pause management."
    alert.addButton(withTitle: "Save")
    alert.addButton(withTitle: "Cancel")
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.placeholderString = "Administrator password"
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let password = field.stringValue
    field.stringValue = ""
    guard !password.isEmpty, !password.contains("\n"), !password.contains("\r"), !password.contains("\0"), password.utf8.count <= 1024 else {
      showError(title: "Could Not Save Password", message: AdministratorCredentials.CredentialError.invalidPassword.localizedDescription)
      return
    }

    isUpdatingKeepAlive = true
    refreshKeepAliveItem()
    setStatus("Verifying administrator password…")
    managementQueue.async { [weak self] in
      guard let self else { return }
      var passwordWasSaved = false
      do {
        try SudoRunner.validate(Data(password.utf8))
        try self.credentials.save(password)
        passwordWasSaved = true
        // Permit any Keychain access confirmation now, then verify silent access.
        _ = try self.credentials.load(allowInteraction: true)
        _ = try self.credentials.load(allowInteraction: false)
        DispatchQueue.main.async {
          self.setStatus("Administrator password saved")
          self.isUpdatingKeepAlive = false
          self.refreshKeepAliveItem()
        }
      } catch {
        DispatchQueue.main.async {
          self.isUpdatingKeepAlive = false
          self.refreshKeepAliveItem()
          if passwordWasSaved {
            self.setStatus("Password saved; Keychain access check failed")
            self.showError(
              title: "Password Saved, but Access Check Failed",
              message: "The password remains in Keychain. Use Remove Saved Password to delete it. \(error.localizedDescription)"
            )
          } else {
            self.setStatus("Could not save administrator password")
            self.showError(title: "Could Not Save Password", message: error.localizedDescription)
          }
        }
      }
    }
  }

  @objc private func removeAdministratorPassword() {
    guard !isUpdatingKeepAlive else { return }
    do {
      try credentials.remove()
      setStatus("Saved administrator password removed")
    } catch {
      showError(title: "Could Not Remove Password", message: error.localizedDescription)
    }
  }

  @objc private func restoreShifteeManagement() {
    guard !isUpdatingKeepAlive else { return }
    isUpdatingKeepAlive = true
    setStatus("Restoring Shiftee management…")
    refreshKeepAliveItem()

    managementQueue.async { [weak self] in
      guard let self else { return }
      do {
        try self.keepAlive.restore()
        DispatchQueue.main.async {
          self.setStatus("Shiftee management restored")
          self.isUpdatingKeepAlive = false
          self.refreshKeepAliveItem()
        }
      } catch {
        DispatchQueue.main.async {
          self.setStatus("Could not restore Shiftee management")
          self.isUpdatingKeepAlive = false
          self.refreshKeepAliveItem()
          self.showError(title: "Could Not Restore Shiftee Management", message: error.localizedDescription)
        }
      }
    }
  }

  private func refreshKeepAliveItem() {
    guard let item = restoreKeepAliveMenuItem else { return }
    let state = keepAlive.state()
    savePasswordMenuItem?.isEnabled = !isUpdatingKeepAlive
    removePasswordMenuItem?.isEnabled = !isUpdatingKeepAlive
    item.isEnabled = state == .pausedByUnshiftee && !isUpdatingKeepAlive
    switch state {
    case .unavailable: item.title = "Shiftee Management Not Found"
    case .active: item.title = "Shiftee Management Active"
    case .pausedByUnshiftee: item.title = "Restore Shiftee Management"
    case .pausedExternally: item.title = "Shiftee Management Paused Externally"
    case .invalidPause: item.title = "Shiftee Pause File Invalid"
    }
  }

  @objc private func toggleLaunchAtLogin() {
    let service = SMAppService.mainApp

    do {
      switch service.status {
      case .enabled:
        try service.unregister()
      case .requiresApproval:
        SMAppService.openSystemSettingsLoginItems()
      case .notFound, .notRegistered:
        try service.register()
        if service.status == .requiresApproval {
          SMAppService.openSystemSettingsLoginItems()
        }
      @unknown default:
        try service.register()
      }
      refreshLaunchAtLoginItem()
    } catch {
      showError(
        title: "Could Not Update Launch at Login",
        message: error.localizedDescription
      )
    }
  }

  @objc private func showAbout() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.orderFrontStandardAboutPanel(nil)
  }

  @objc private func showDisclaimer() {
    let alert = makeDisclaimerAlert()
    alert.addButton(withTitle: "Close")
    alert.addButton(withTitle: "Open Full Disclaimer")

    if alert.runModal() == .alertSecondButtonReturn {
      openFullDisclaimer()
    }
  }

  private func requireDisclaimerAcceptance() -> Bool {
    let acceptedVersion = UserDefaults.standard.integer(forKey: Disclaimer.acceptanceKey)
    guard acceptedVersion < Disclaimer.currentVersion else { return true }

    while true {
      let alert = makeDisclaimerAlert()
      alert.addButton(withTitle: "I Understand")
      alert.addButton(withTitle: "Quit")
      alert.addButton(withTitle: "Read Full Disclaimer")

      switch alert.runModal() {
      case .alertFirstButtonReturn:
        UserDefaults.standard.set(
          Disclaimer.currentVersion,
          forKey: Disclaimer.acceptanceKey
        )
        return true
      case .alertThirdButtonReturn:
        openFullDisclaimer()
      default:
        return false
      }
    }
  }

  private func makeDisclaimerAlert() -> NSAlert {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = Disclaimer.title
    alert.informativeText = Disclaimer.summary
    return alert
  }

  private func openFullDisclaimer() {
    guard let url = Bundle.main.url(forResource: "DISCLAIMER", withExtension: "md") else {
      showError(
        title: "Disclaimer Not Found",
        message: "The application bundle does not contain DISCLAIMER.md."
      )
      return
    }

    NSWorkspace.shared.open(url)
  }

  private func refreshLaunchAtLoginItem() {
    guard let launchAtLoginMenuItem else { return }

    switch SMAppService.mainApp.status {
    case .enabled:
      launchAtLoginMenuItem.title = "Launch at Login"
      launchAtLoginMenuItem.state = .on
      launchAtLoginMenuItem.isEnabled = true
    case .requiresApproval:
      launchAtLoginMenuItem.title = "Launch at Login (Approval Required)"
      launchAtLoginMenuItem.state = .mixed
      launchAtLoginMenuItem.isEnabled = true
    case .notFound:
      launchAtLoginMenuItem.title = "Launch at Login (App Not Found)"
      launchAtLoginMenuItem.state = .off
      launchAtLoginMenuItem.isEnabled = false
    case .notRegistered:
      launchAtLoginMenuItem.title = "Launch at Login"
      launchAtLoginMenuItem.state = .off
      launchAtLoginMenuItem.isEnabled = true
    @unknown default:
      launchAtLoginMenuItem.title = "Launch at Login"
      launchAtLoginMenuItem.state = .off
      launchAtLoginMenuItem.isEnabled = true
    }
  }

  private func refreshCheckIntervalItems() {
    for (interval, item) in checkIntervalMenuItems {
      item.state = interval == checkInterval ? .on : .off
    }
  }

  private func handleMonitorResult(_ result: LoginItemCheckResult) {
    switch result {
    case .absent:
      setStatus("Shiftee login item is absent")
    case .removed:
      setStatus("Removed Shiftee login item")
    case .failed(let message):
      let firstLine = message.split(separator: "\n").first.map(String.init) ?? message
      setStatus("Check failed: \(firstLine)")
    }
  }

  private func setStatus(_ message: String) {
    let timestamp = timeFormatter.string(from: Date())
    statusMenuItem?.title = "\(message) · \(timestamp)"
  }

  private func showError(title: String, message: String) {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = title
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }
}
