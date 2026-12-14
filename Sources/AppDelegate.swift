import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let configStore = QuickAskConfigStore()
    private let keychainStore = KeychainStore()
    private let geminiClient = GeminiClient()
    private var config: QuickAskConfig = .defaultConfig()

    private let hotKeyEngine = HotKeyEngine()
    private var viewModel: QuickAskViewModel?
    private var panelController: QuickAskPanelController?
    private var settingsViewModel: SettingsViewModel?
    private var settingsController: SettingsWindowController?
    private var onboardingController: OnboardingWindowController?
    private var statusItem: NSStatusItem?
    private var hotKeyRegistrationFailed = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if terminateIfDuplicateInstanceRunning() {
            return
        }

        installStandardEditMenu()

        config = configStore.load()
        let vm = QuickAskViewModel(
            config: config,
            geminiClient: geminiClient,
            keychainStore: keychainStore
        )
        let panel = QuickAskPanelController(viewModel: vm)
        let settingsVM = SettingsViewModel(
            config: config,
            keychainStore: keychainStore,
            geminiClient: geminiClient
        )
        let settings = SettingsWindowController(viewModel: settingsVM)
        let onboardingVM = OnboardingViewModel(
            keychainStore: keychainStore,
            geminiClient: geminiClient,
            geminiModel: config.geminiModel
        )
        let onboarding = OnboardingWindowController(viewModel: onboardingVM)

        onboardingVM.onCompleted = { [weak self] in
            guard let self else {
                return
            }
            var updated = self.config
            updated.provider = .geminiAPI
            self.applyUpdatedConfig(updated)
            self.settingsViewModel?.syncExternalConfig(updated)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.onboardingController?.close()
                self?.viewModel?.presentFirstRunCoachIfNeeded()
                self?.panelController?.show(resetFirst: false)
            }
        }

        vm.onOpenSettings = { [weak self] in
            self?.panelController?.hide(restorePreviousApp: false)
            self?.settingsController?.show()
        }

        vm.onOpenOnboarding = { [weak self] in
            self?.panelController?.hide(restorePreviousApp: false)
            self?.onboardingController?.show()
        }

        settingsVM.onRecordingStateChanged = { [weak self] recording in
            self?.hotKeyEngine.setSuspended(recording)
        }

        settingsVM.onConfigChanged = { [weak self] updated in
            self?.applyUpdatedConfig(updated)
        }

        hotKeyEngine.onTriggered = { [weak self] in
            self?.panelController?.toggle()
        }

        self.viewModel = vm
        self.panelController = panel
        self.settingsViewModel = settingsVM
        self.settingsController = settings
        self.onboardingController = onboarding

        let registered = hotKeyEngine.register(config.hotKey)
        hotKeyRegistrationFailed = !registered
        setupStatusItem()

        if hotKeyRegistrationFailed {
            settingsVM.statusMessage =
                "⚠️ \(config.hotKey.displayCombo) 단축키가 다른 앱과 충돌합니다. 설정에서 다른 조합으로 변경해 주세요."
            presentHotKeyConflictAlert(combo: config.hotKey.displayCombo)
        } else if config.provider == .geminiAPI && keychainStore.loadAPIKey() == nil {
            onboarding.show()
        } else {
            vm.presentFirstRunCoachIfNeeded()
            if vm.showFirstRunCoach {
                panel.show(resetFirst: false)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        panelController?.show(resetFirst: false)
        return true
    }

    private func applyUpdatedConfig(_ updated: QuickAskConfig) {
        let sanitized = updated.sanitized()
        config = sanitized
        try? configStore.save(sanitized)
        viewModel?.applyConfig(sanitized)
        let registered = hotKeyEngine.register(sanitized.hotKey)
        hotKeyRegistrationFailed = !registered
        if !registered {
            settingsViewModel?.statusMessage =
                "⚠️ \(sanitized.hotKey.displayCombo) 단축키가 다른 앱과 충돌합니다. 다른 조합으로 변경해 주세요."
        }
        rebuildStatusMenu()
    }

    private func terminateIfDuplicateInstanceRunning() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            return false
        }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
        guard let existing = others.first else {
            return false
        }
        existing.activate()
        NSApp.terminate(nil)
        return true
    }

    private func presentHotKeyConflictAlert(combo: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "전역 단축키(\(combo)) 충돌"
        alert.informativeText =
            "다른 앱이 \(combo) 단축키를 이미 사용 중입니다. 설정에서 Ppoing 단축키를 변경하거나 충돌 앱의 단축키를 해제해 주세요."
        alert.addButton(withTitle: "설정 열기")
        alert.addButton(withTitle: "나중에")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn {
            settingsController?.show()
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "Ppoing")
            button.image?.isTemplate = true
        }
        statusItem = item
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        guard let statusItem else {
            return
        }
        let menu = NSMenu()

        if hotKeyRegistrationFailed {
            let conflictItem = NSMenuItem(
                title: "⚠️ 단축키 충돌 (\(config.hotKey.displayCombo)) — 설정에서 변경",
                action: #selector(openSettings),
                keyEquivalent: ""
            )
            conflictItem.target = self
            menu.addItem(conflictItem)
            menu.addItem(.separator())
        }

        let openItem = NSMenuItem(
            title: "Ppoing 열기 (\(config.hotKey.displayCombo))",
            action: #selector(openPanel),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "설정…",
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "종료",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    /// Provides standard Cmd+C/V/X/A/Z menu actions for LSUIElement text fields.
    private func installStandardEditMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit Ppoing", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func openPanel() {
        panelController?.show(resetFirst: false)
    }

    @objc private func openSettings() {
        settingsController?.show()
    }

    @objc private func openOnboarding() {
        onboardingController?.show()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
