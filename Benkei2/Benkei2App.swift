import SwiftUI
import AppKit
import ServiceManagement

/// Login item registration. Enabled by default on first launch.
enum LaunchAtLogin {
    private static let defaultAppliedKey = "LaunchAtLoginDefaultApplied"

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    static func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            NSLog("Failed to \(enabled ? "register" : "unregister") login item: \(error)")
        }
    }

    /// Turn on automatic launch the first time the app runs, then respect the user's choice.
    static func applyDefaultIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: defaultAppliedKey) else { return }
        defaults.set(true, forKey: defaultAppliedKey)
        setEnabled(true)
    }
}

class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    private var permissionMenuItem: NSMenuItem?
    private var permissionSeparatorItem: NSMenuItem?
    private var toggleMenuItem: NSMenuItem?
    private var launchAtLoginMenuItem: NSMenuItem?
    private let onboardingWindowController = OnboardingWindowController()
    private let koyumeishiWindowController = KoyumeishiWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        NotificationCenter.default.addObserver(self, selector: #selector(remapperStatusChanged(_:)), name: KeyRemapper.statusChangedNotification, object: nil)

        // Status bar icon initialization
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        configureStatusMenu()

        // Start key remapping
        KeyRemapper.shared.start()
        refreshRemapperUI()

        if KeyRemapper.shared.tapState == .running {
            LaunchAtLogin.applyDefaultIfNeeded()
        } else if KeyRemapper.shared.shouldShowOnboardingOnLaunch {
            onboardingWindowController.show()
        }
    }

    @objc func toggleEnabled() {
        KeyRemapper.shared.toggleEnabled()
        refreshRemapperUI()
    }

    @objc func openPermissionSetup() {
        onboardingWindowController.show()
    }

    @objc func openKoyumeishiEditor() {
        koyumeishiWindowController.show()
    }

    @objc func toggleLaunchAtLogin() {
        LaunchAtLogin.setEnabled(!LaunchAtLogin.isEnabled)
        refreshLaunchAtLoginUI()
    }

    func updateStatusBarIcon() {
        if let button = statusItem.button {
            let imageName = KeyRemapper.shared.isActive ? "Benkei_active" : "Benkei_inactive"
            button.image = NSImage(named: imageName)
            button.image?.isTemplate = true
        }
    }

    private var permissionRequiredMenuTitle: String {
        switch KeyRemapper.shared.permissionModel {
        case .legacyAccessibility:
            return "⚠️ アクセシビリティ権限が必要です…"
        case .deviceControlAndDataAccess, .systemAndAppProtectionOverride:
            return "⚠️ キー入力の許可が必要です…"
        }
    }

    private func configureStatusMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        let permissionItem = NSMenuItem(title: permissionRequiredMenuTitle, action: #selector(openPermissionSetup), keyEquivalent: "")
        permissionItem.target = self
        permissionMenuItem = permissionItem
        menu.addItem(permissionItem)

        let permissionSeparator = NSMenuItem.separator()
        permissionSeparatorItem = permissionSeparator
        menu.addItem(permissionSeparator)

        let toggleItem = NSMenuItem(title: "薙刀式かな入力", action: #selector(toggleEnabled), keyEquivalent: "")
        toggleItem.target = self
        toggleMenuItem = toggleItem
        menu.addItem(toggleItem)

        let koyumeishiItem = NSMenuItem(title: "固有名詞の編集…", action: #selector(openKoyumeishiEditor), keyEquivalent: "")
        koyumeishiItem.target = self
        menu.addItem(koyumeishiItem)

        let launchItem = NSMenuItem(title: "ログイン時に起動", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchItem.target = self
        launchItem.state = LaunchAtLogin.isEnabled ? .on : .off
        launchAtLoginMenuItem = launchItem
        menu.addItem(launchItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "終了", action: #selector(terminate), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        refreshRemapperUI()
    }

    private func refreshRemapperUI() {
        let state = KeyRemapper.shared.tapState
        let isRunning = (state == .running)

        switch state {
        case .running:
            permissionMenuItem?.isHidden = true
            permissionSeparatorItem?.isHidden = true
        case .relaunching:
            permissionMenuItem?.title = "権限を反映するため再起動中…"
            permissionMenuItem?.isHidden = false
            permissionSeparatorItem?.isHidden = false
        case .failed:
            permissionMenuItem?.title = "⚠️ キー入力の監視を開始できません…"
            permissionMenuItem?.isHidden = false
            permissionSeparatorItem?.isHidden = false
        case .waitingForPermission, .stopped:
            permissionMenuItem?.title = permissionRequiredMenuTitle
            permissionMenuItem?.isHidden = false
            permissionSeparatorItem?.isHidden = false
        }

        toggleMenuItem?.isEnabled = isRunning
        toggleMenuItem?.state = KeyRemapper.shared.isActive ? .on : .off
        updateStatusBarIcon()
    }

    private func refreshLaunchAtLoginUI() {
        launchAtLoginMenuItem?.state = LaunchAtLogin.isEnabled ? .on : .off
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshRemapperUI()
        refreshLaunchAtLoginUI()
    }

    @objc private func remapperStatusChanged(_ notification: Notification) {
        DispatchQueue.main.async {
            self.refreshRemapperUI()
            if KeyRemapper.shared.tapState == .running {
                LaunchAtLogin.applyDefaultIfNeeded()
                self.refreshLaunchAtLoginUI()
            } else if KeyRemapper.shared.tapState == .failed {
                self.onboardingWindowController.show()
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }
    
    @objc func terminate() {
        NSApp.terminate(nil)
    }
}

@main
struct Benkei2App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    var body: some Scene {
        // Replace WindowGroup with Settings to avoid creating a startup window
        Settings {
            EmptyView()
        }
    }
}
