import AppKit
import SwiftUI
import Combine

/// A wheel of actions that appears around the pointer.
///
/// Hold the hotkey, flick the mouse toward a wedge, let go. There's no travel
/// to a menu bar and no clicking — the gesture is "point in a direction", which
/// your hand can learn without looking.
///
/// The panel is entirely non-interactive (`ignoresMouseEvents`): selection comes
/// from reading the pointer position, so there is no hit-testing to fight with,
/// and while the wheel is up the app underneath still behaves normally.
final class RadialMenuController: ObservableObject {

    enum Item: String, CaseIterable, Identifiable {
        case clipboard, claude, terminal, shelf
        case keepAwake, hideOthers, darkMode, lockScreen

        var id: String { rawValue }

        var title: String {
            switch self {
            case .clipboard: return "Clips"
            case .claude: return "Claude"
            case .terminal: return "Terminal"
            case .shelf: return "Shelf"
            case .keepAwake: return "Keep Awake"
            case .hideOthers: return "Hide Others"
            case .darkMode: return "Dark Mode"
            case .lockScreen: return "Lock"
            }
        }

        var symbol: String {
            switch self {
            case .clipboard: return "doc.on.clipboard"
            case .claude: return "sparkle"
            case .terminal: return "terminal"
            case .shelf: return "tray.full"
            case .keepAwake: return "cup.and.saucer"
            case .hideOthers: return "rectangle.on.rectangle.slash"
            case .darkMode: return "circle.lefthalf.filled"
            case .lockScreen: return "lock"
            }
        }
    }

    @Published private(set) var isVisible = false
    @Published private(set) var selection: Item?

    /// Below this the pointer counts as "centre" — a dead zone so a twitch
    /// doesn't commit to whatever wedge happens to be under the cursor.
    private let deadZone: CGFloat = 26
    private let radius: CGFloat = 118

    private weak var state: NotchState?
    private var panel: NSPanel?
    private var centre: CGPoint = .zero
    private var shownAt = Date.distantPast
    private var clickMonitors: [Any] = []
    private var stickyMode = false

    init(state: NotchState) {
        self.state = state
    }

    // MARK: - Show / hide

    func show() {
        guard !isVisible else { return }

        centre = NSEvent.mouseLocation
        selection = nil
        shownAt = Date()
        stickyMode = false

        buildPanelIfNeeded()
        guard let panel else { return }

        let size = CGFloat(radius * 2 + 60)
        panel.setFrame(NSRect(x: centre.x - size / 2,
                              y: centre.y - size / 2,
                              width: size,
                              height: size),
                       display: true)
        panel.orderFrontRegardless()
        isVisible = true

        installClickMonitors()
    }

    /// Called when the hotkey is released.
    ///
    /// A quick tap means "leave it up and let me click" — a hold means the user
    /// is already pointing at what they want, so commit it.
    func hotKeyReleased() {
        guard isVisible else { return }

        if Date().timeIntervalSince(shownAt) < 0.28 && selection == nil {
            stickyMode = true
            return
        }
        commit()
    }

    func commit() {
        let chosen = selection
        hide()
        if let chosen { perform(chosen) }
    }

    func cancel() {
        hide()
    }

    func hide() {
        guard isVisible else { return }
        isVisible = false
        selection = nil
        stickyMode = false
        panel?.orderOut(nil)
        removeClickMonitors()
    }

    // MARK: - Pointer tracking

    /// Driven by the controller's existing 20 Hz poll.
    func updatePointer(_ location: CGPoint) {
        guard isVisible else { return }

        let dx = location.x - centre.x
        let dy = location.y - centre.y
        let distance = sqrt(dx * dx + dy * dy)

        guard distance > deadZone else {
            if selection != nil { selection = nil }
            return
        }

        // Screen coordinates are y-up; wedge 0 sits at the top and they run
        // clockwise, which is how people describe them.
        var angle = atan2(dx, dy)
        if angle < 0 { angle += 2 * .pi }

        let count = Item.allCases.count
        let step = 2 * Double.pi / Double(count)
        let index = Int(((angle + step / 2) / step).rounded(.down)) % count

        let candidate = Item.allCases[index]
        if selection != candidate { selection = candidate }
    }

    // MARK: - Actions

    private func perform(_ item: Item) {
        guard let state else { return }
        switch item {
        case .clipboard: state.open(tab: .clipboard)
        case .claude: state.open(tab: .claude)
        case .terminal: state.open(tab: .terminal)
        case .shelf: state.open(tab: .shelf)
        case .keepAwake: state.systemActions.toggleKeepAwake()
        case .hideOthers: state.systemActions.hideAllOtherApps()
        case .darkMode: state.systemActions.toggleDarkMode()
        case .lockScreen: state.systemActions.lockScreen()
        }
    }

    // MARK: - Panel

    private func buildPanelIfNeeded() {
        guard panel == nil else { return }

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none

        // Purely a picture. Everything about selection comes from the pointer
        // poll, so the wheel never steals a click from the app underneath.
        panel.ignoresMouseEvents = true

        let hosting = NSHostingView(rootView: RadialMenuView(controller: self))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
    }

    // MARK: - Click handling (tap mode)

    private func installClickMonitors() {
        removeClickMonitors()

        let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] _ in
            guard let self, self.stickyMode else { return }
            DispatchQueue.main.async { self.commit() }
        }

        let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
            [weak self] event in
            guard let self, self.stickyMode else { return event }
            DispatchQueue.main.async { self.commit() }
            return nil
        }

        let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible, event.keyCode == 53 else { return event }
            self.cancel()
            return nil
        }

        clickMonitors = [global, local, escape].compactMap { $0 }
    }

    private func removeClickMonitors() {
        for monitor in clickMonitors { NSEvent.removeMonitor(monitor) }
        clickMonitors = []
    }

    var wheelRadius: CGFloat { radius }
}
