import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var controller: NotchController?
    private var statusItem: NSStatusItem?
    private var screenObserver: NSObjectProtocol?
    private var permissions: PermissionsService?
    private var setup: SetupWindowController?
    private let updates = UpdateService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = NotchController()
        controller.start()
        self.controller = controller

        let permissions = PermissionsService(media: controller.state.media,
                                             dock: controller.state.dock)
        self.permissions = permissions
        self.setup = SetupWindowController(permissions: permissions) { [weak self] in
            // Whatever was granted during setup may have switched features on,
            // so re-evaluate rather than waiting for the next toggle.
            self?.controller?.state.syncOptionalServices()
            self?.controller?.state.onDockSurfacesChange()
        }

        buildStatusItem()

        // Deliberately after the UI is up and on a delay: a launch-time network
        // call that blocks anything visible is a bad trade for a version number.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.updates.checkIfDue()
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.controller?.relayout()
        }

        // A first launch with no Dock icon, no window and a notch you have to
        // already know about is indistinguishable from a launch that failed.
        // Show the setup window once; after that, just wave.
        if Preferences.shared.hasCompletedSetup {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.controller?.state.showHUD(.none, duration: 1.2)
            }
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.setup?.show()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        controller?.stop()
    }

    /// Two jobs: `open -a NotchDeck ~/file.pdf` drops files onto the shelf, and
    /// `open "notchdeck://…"` drives the app from Shortcuts or a script.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let state = controller?.state else { return }

        var files: [URL] = []
        for url in urls {
            if url.scheme?.lowercased() == AutomationRouter.scheme {
                AutomationRouter.handle(url, state: state)
            } else if url.isFileURL {
                files.append(url)
            }
        }
        if !files.isEmpty { state.accept(urls: files) }
    }

    // MARK: - Menu bar

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled",
                                     accessibilityDescription: "NotchDeck")
        item.button?.image?.isTemplate = true

        let menu = NSMenu()
        menu.delegate = self

        menu.addItem(action("Toggle Notch", #selector(toggleNotch)))
        menu.addItem(action("Clipboard History", #selector(openClipboardTab)))
        menu.addItem(action("Desk Controls", #selector(openDeskTab)))
        menu.addItem(action("Open Terminal", #selector(openTerminalTab)))
        menu.addItem(action("Ask Claude", #selector(openClaudeTab)))
        menu.addItem(action("Hotkeys & Appearance…", #selector(openDeskTab)))

        menu.addItem(.separator())

        menu.addItem(action("Setup & Permissions…", #selector(openSetup)))
        menu.addItem(action("Check for Updates…", #selector(checkForUpdates)))
        menu.addItem(action("Help", #selector(openHelp)))

        menu.addItem(.separator())

        menu.addItem(toggleItem("Open on Hover", #selector(toggleHover), \.openOnHover))
        menu.addItem(toggleItem("Music Peek While Collapsed", #selector(toggleMediaPeek), \.liveMediaPeek))
        menu.addItem(toggleItem("Charging HUD", #selector(toggleBatteryHUD), \.batteryHUD))
        menu.addItem(toggleItem("Output Device HUD", #selector(toggleAudioDeviceHUD), \.audioDeviceHUD))
        menu.addItem(toggleItem("Record Clipboard History", #selector(toggleClipboardHistory), \.clipboardHistory))
        menu.addItem(toggleItem("Remember Volume Per Device", #selector(toggleVolumeMemory), \.rememberVolumePerDevice))
        menu.addItem(toggleItem("Bluetooth Battery Alerts", #selector(toggleDeviceAlerts), \.deviceBatteryAlerts))
        menu.addItem(toggleItem("Stay Quiet During Focus", #selector(toggleRespectFocus), \.respectFocus))
        menu.addItem(toggleItem("Check for Updates Automatically", #selector(toggleUpdateChecks), \.checkForUpdates))
        menu.addItem(toggleItem("Hide During Mission Control", #selector(toggleMissionControlHiding), \.hideDuringMissionControl))
        menu.addItem(toggleItem("Dock Split Deck", #selector(toggleDockDeck), \.dockDeck))

        menu.addItem(.separator())

        menu.addItem(action("Clear Shelf", #selector(clearShelf)))
        menu.addItem(action("Refresh Devices", #selector(refreshDevices)))

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Quit NotchDeck",
                                action: #selector(NSApplication.terminate(_:)),
                                keyEquivalent: "q"))

        item.menu = menu
        statusItem = item
    }

    private func action(_ title: String, _ selector: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        return item
    }

    /// Menu items whose tick should reflect a preference. The key path is
    /// stashed on the item so `menuNeedsUpdate` can refresh every tick at once
    /// instead of each handler remembering to.
    private func toggleItem(_ title: String,
                            _ selector: Selector,
                            _ keyPath: ReferenceWritableKeyPath<Preferences, Bool>) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
        item.target = self
        item.representedObject = keyPath
        item.state = Preferences.shared[keyPath: keyPath] ? .on : .off
        return item
    }

    // MARK: - Actions

    @objc private func toggleNotch() { controller?.toggle() }
    @objc private func openTerminalTab() { controller?.state.open(tab: .terminal) }
    @objc private func openClaudeTab() { controller?.state.open(tab: .claude) }
    @objc private func openClipboardTab() { controller?.state.open(tab: .clipboard) }
    @objc private func openDeskTab() { controller?.state.open(tab: .desk) }

    @objc private func toggleHover(_ sender: NSMenuItem) { flip(sender, \.openOnHover) }
    @objc private func toggleBatteryHUD(_ sender: NSMenuItem) { flip(sender, \.batteryHUD) }
    @objc private func toggleMediaPeek(_ sender: NSMenuItem) { flip(sender, \.liveMediaPeek) }
    @objc private func toggleAudioDeviceHUD(_ sender: NSMenuItem) { flip(sender, \.audioDeviceHUD) }
    @objc private func toggleVolumeMemory(_ sender: NSMenuItem) { flip(sender, \.rememberVolumePerDevice) }
    @objc private func toggleRespectFocus(_ sender: NSMenuItem) { flip(sender, \.respectFocus) }
    @objc private func toggleUpdateChecks(_ sender: NSMenuItem) { flip(sender, \.checkForUpdates) }

    @objc private func toggleClipboardHistory(_ sender: NSMenuItem) {
        flip(sender, \.clipboardHistory)
        controller?.state.syncOptionalServices()
    }

    @objc private func toggleDeviceAlerts(_ sender: NSMenuItem) {
        flip(sender, \.deviceBatteryAlerts)
        controller?.state.syncOptionalServices()
    }

    @objc private func toggleMissionControlHiding(_ sender: NSMenuItem) {
        flip(sender, \.hideDuringMissionControl)
        controller?.forceVisible()
    }

    @objc private func toggleDockDeck(_ sender: NSMenuItem) {
        flip(sender, \.dockDeck)
        applyDockSurfaces()
    }

    /// Both Dock features read icon positions, which needs Accessibility —
    /// prompt right here rather than leaving a switch that silently does nothing.
    private func applyDockSurfaces() {
        guard let state = controller?.state else { return }
        if Preferences.shared.dockDeck,
           !state.dock.trusted {
            state.dock.refreshTrust(prompting: true)
        }
        state.onDockSurfacesChange()
    }

    /// Always performs a real check, unlike the daily launch one — pressing a
    /// button labelled "Check" and having nothing happen is worse than waiting.
    @objc private func checkForUpdates() {
        updates.check { [weak self] found in
            guard let self else { return }
            let alert = NSAlert()
            if found, let release = self.updates.available {
                alert.messageText = "NotchDeck \(release.version) is available"
                alert.informativeText = "You're on \(self.updates.currentVersion)."
                alert.addButton(withTitle: "View Release")
                alert.addButton(withTitle: "Later")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn {
                    self.updates.openReleasePage()
                }
            } else {
                alert.messageText = "You're up to date"
                alert.informativeText = "NotchDeck \(self.updates.currentVersion) is the latest version."
                alert.addButton(withTitle: "OK")
                NSApp.activate(ignoringOtherApps: true)
                alert.runModal()
            }
        }
    }

    @objc private func openSetup() {
        permissions?.refresh()
        setup?.show()
    }

    /// Opens the README next to the installed app. Written by the build script,
    /// so it's always the documentation for the version actually running.
    @objc private func openHelp() {
        let bundled = Bundle.main.url(forResource: "README", withExtension: "md")
        if let bundled, FileManager.default.fileExists(atPath: bundled.path) {
            NSWorkspace.shared.open(bundled)
            return
        }
        // No bundled copy — fall back to the setup window, which covers the
        // same ground for anything you'd actually need at runtime.
        setup?.show()
    }

    @objc private func clearShelf() { controller?.state.shelf.clear() }
    @objc private func refreshDevices() { controller?.state.bluetooth.refresh() }

    private func flip(_ sender: NSMenuItem, _ keyPath: ReferenceWritableKeyPath<Preferences, Bool>) {
        Preferences.shared[keyPath: keyPath].toggle()
        sender.state = Preferences.shared[keyPath: keyPath] ? .on : .off
    }
}

extension AppDelegate: NSMenuDelegate {
    /// Preferences can also change from inside the notch, so re-sync the ticks
    /// every time the menu is opened rather than trusting them to stay right.
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items {
            guard let keyPath = item.representedObject as? ReferenceWritableKeyPath<Preferences, Bool> else {
                continue
            }
            item.state = Preferences.shared[keyPath: keyPath] ? .on : .off
        }
    }
}
