import AppKit
import SwiftUI
import Combine

/// A widget panel that lives *on the desktop* — above the wallpaper, behind
/// your windows.
///
/// Deliberately not another floating overlay. It's there when you clear the
/// desk and gone the moment you're working, which is the right relationship for
/// glanceable information: no dismissing, no covering anything, no decisions.
///
/// It ignores mouse events entirely, so clicking through it to the desktop
/// behaves exactly as if it weren't there.
final class DashboardController: ObservableObject {

    enum Corner: String, CaseIterable, Identifiable {
        case topLeft, topRight, bottomLeft, bottomRight
        var id: String { rawValue }

        var title: String {
            switch self {
            case .topLeft: return "Top left"
            case .topRight: return "Top right"
            case .bottomLeft: return "Bottom left"
            case .bottomRight: return "Bottom right"
            }
        }
    }

    @Published private(set) var isVisible = false

    private weak var state: NotchState?
    private var panel: NSPanel?
    private var screenObserver: NSObjectProtocol?

    private let size = CGSize(width: 320, height: 430)
    private let margin: CGFloat = 28

    init(state: NotchState) {
        self.state = state
    }

    // MARK: - Lifecycle

    func start() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reposition()
        }
        applyPreference()
    }

    func stop() {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        hide()
    }

    func applyPreference() {
        if Preferences.shared.desktopDashboard { show() } else { hide() }
    }

    func show() {
        guard let state else { return }
        buildPanelIfNeeded()
        guard let panel else { return }

        reposition()
        panel.orderFrontRegardless()
        isVisible = true
        state.dashboardVisible = true
    }

    func hide() {
        guard isVisible || panel != nil else { return }
        panel?.orderOut(nil)
        isVisible = false
        state?.dashboardVisible = false
    }

    // MARK: - Placement

    func reposition() {
        guard let panel,
              let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        // `visibleFrame` keeps it clear of the menu bar and Dock.
        let area = screen.visibleFrame
        let corner = Preferences.shared.dashboardCorner

        let x: CGFloat
        let y: CGFloat
        switch corner {
        case .topLeft:
            x = area.minX + margin
            y = area.maxY - size.height - margin
        case .topRight:
            x = area.maxX - size.width - margin
            y = area.maxY - size.height - margin
        case .bottomLeft:
            x = area.minX + margin
            y = area.minY + margin
        case .bottomRight:
            x = area.maxX - size.width - margin
            y = area.minY + margin
        }

        panel.setFrame(NSRect(x: x.rounded(), y: y.rounded(),
                              width: size.width, height: size.height),
                       display: true)
    }

    // MARK: - Panel

    private func buildPanelIfNeeded() {
        guard panel == nil, let state else { return }

        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none

        // One notch above the desktop icons: on the wallpaper, under every real
        // window. This is what makes it feel like part of the desktop rather
        // than something floating in the way.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

        // `.stationary` is right here (unlike the notch panel) — the dashboard
        // should sit still during Exposé the way the desktop does.
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        // Never intercepts anything: clicks, drags and Finder selection on the
        // desktop all behave as if it weren't there.
        panel.ignoresMouseEvents = true

        let hosting = NSHostingView(rootView: DashboardView(state: state))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        self.panel = panel
    }
}
