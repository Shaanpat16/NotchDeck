import AppKit
import SwiftUI
import Combine

/// A second strip that splits off from the Dock.
///
/// The Dock is for launching apps and it's good at that. Everything else people
/// want near it — the file that just downloaded, the thing on the shelf, the
/// text you copied — gets crammed into Stacks or a menu bar icon. This is a
/// separate strip sitting flush against the Dock on the same edge, holding
/// exactly those things.
///
/// It tracks the real Dock's position via `DockService`, so it stays glued to
/// it when the Dock resizes, changes edge, or magnifies.
final class DockDeckController: ObservableObject {

    enum Section: String, CaseIterable, Identifiable {
        case downloads, shelf, clips
        var id: String { rawValue }

        var title: String {
            switch self {
            case .downloads: return "Downloads"
            case .shelf: return "Shelf"
            case .clips: return "Clips"
            }
        }

        var symbol: String {
            switch self {
            case .downloads: return "arrow.down.circle"
            case .shelf: return "tray.full"
            case .clips: return "doc.on.clipboard"
            }
        }
    }

    @Published var section: Section = .downloads
    @Published private(set) var isVisible = false

    private weak var state: NotchState?
    private weak var dock: DockService?
    private var panel: NSPanel?
    private var lastAnchor: CGRect = .zero
    /// Set when `show()` was asked for before the Dock's position was known.
    private var pendingShow = false

    /// Gap between the real Dock and this strip — enough to read as a separate
    /// object rather than a glitch in the Dock's background.
    private let gap: CGFloat = 10
    private let thickness: CGFloat = 96
    private let maxLength: CGFloat = 520

    init(state: NotchState, dock: DockService) {
        self.state = state
        self.dock = dock
    }

    // MARK: - Lifecycle

    func start() {
        applyPreference()
    }

    func stop() {
        hide()
    }

    func applyPreference() {
        if Preferences.shared.dockDeck { show() } else { hide() }
    }

    func show() {
        guard let state, let dock else { return }
        state.downloads.start()
        buildPanelIfNeeded()
        guard let panel else { return }

        // Until Accessibility is granted `dockFrame` is empty, and showing the
        // panel then parked it in the bottom-left corner of the screen looking
        // broken. Wait for a real anchor; the poll calls `reposition` on every
        // fourth tick, so it appears the moment permission lands.
        guard !dock.dockFrame.isEmpty else {
            pendingShow = true
            return
        }

        pendingShow = false
        reposition(force: true)
        panel.orderFrontRegardless()
        isVisible = true
    }

    func hide() {
        pendingShow = false
        guard isVisible || panel != nil else { return }
        panel?.orderOut(nil)
        isVisible = false
        state?.downloads.stop()
    }

    // MARK: - Placement

    /// Called from the shared poll. Cheap unless the Dock actually moved.
    func reposition(force: Bool = false) {
        // Waiting on permission: retry the show now that we may have a frame.
        if pendingShow {
            show()
            return
        }
        guard isVisible || force, let panel, let dock else { return }

        let anchor = dock.dockFrame
        guard !anchor.isEmpty else { return }
        guard force || anchor != lastAnchor else { return }
        lastAnchor = anchor

        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame

        let frame: NSRect
        switch dock.edge {
        case .bottom:
            // Sits directly above the Dock, left-aligned with it, so the two
            // read as one assembly that has been split in half.
            let width = min(maxLength, visible.width - 40)
            let x = min(max(anchor.minX, visible.minX + 12), visible.maxX - width - 12)
            frame = NSRect(x: x, y: anchor.maxY + gap, width: width, height: thickness)

        case .left:
            let height = min(maxLength, visible.height - 40)
            let y = min(max(anchor.minY, visible.minY + 12), visible.maxY - height - 12)
            frame = NSRect(x: anchor.maxX + gap, y: y, width: thickness, height: height)

        case .right:
            let height = min(maxLength, visible.height - 40)
            let y = min(max(anchor.minY, visible.minY + 12), visible.maxY - height - 12)
            frame = NSRect(x: anchor.minX - thickness - gap, y: y,
                           width: thickness, height: height)
        }

        panel.setFrame(frame.integral, display: true)
    }

    var isVertical: Bool {
        guard let dock else { return false }
        return dock.edge != .bottom
    }

    // MARK: - Panel

    private func buildPanelIfNeeded() {
        guard panel == nil, let state else { return }

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: maxLength, height: thickness),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered,
                            defer: false)
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none

        // Same level as the notch panel: above the menu bar and the Dock,
        // ordinary enough to be a drag destination.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        // Files can be dropped here as well as on the notch — this is where
        // people already drag things.
        let dropView = NotchDropView(frame: NSRect(origin: .zero, size: panel.frame.size))
        dropView.state = state
        dropView.autoresizingMask = [.width, .height]

        let hosting = NSHostingView(rootView: DockDeckView(controller: self, state: state))
        hosting.frame = dropView.bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.unregisterDraggedTypes()
        dropView.addSubview(hosting)

        panel.contentView = dropView
        self.panel = panel
    }
}
