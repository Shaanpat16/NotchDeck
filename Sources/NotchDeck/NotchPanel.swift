import AppKit

/// Borderless, always-on-top panel that hosts the notch UI.
///
/// It sits above the menu bar so it can cover the physical notch, joins every
/// Space, and never steals focus from whatever you are actually working in.
final class NotchPanel: NSPanel {

    init(contentRect: NSRect) {
        super.init(contentRect: contentRect,
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered,
                   defer: false)

        isFloatingPanel = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true

        // Just above the status bar (25), which is just above the menu bar (24).
        // High enough to cover the notch, low enough to be an ordinary window.
        //
        // This used to be `.screenSaver` (1000). That is up in the territory the
        // WindowServer treats specially, and windows that high are unreliable as
        // drag destinations — dropping a file on the notch did nothing and the
        // file sailed on to whatever was behind. Every drop-target utility on
        // the Mac lives around this level for exactly that reason. It also stops
        // the panel drawing over an open menu, which was a known wart.
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 1)

        // NOTE: deliberately *not* `.stationary`. That flag means "unaffected
        // by Exposé — stay visible and pinned", which is exactly what makes the
        // panel hang over Mission Control during a three-finger swipe up.
        // Without it the window participates in the Exposé transition like any
        // other, and `NotchController` additionally hides it while the Dock is
        // driving the screen.
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .ignoresCycle
        ]

        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        isMovable = false
        isMovableByWindowBackground = false
        acceptsMouseMovedEvents = true

        // Always live. There is no per-region click-through on macOS, so the
        // frame itself is kept tight to the notch instead (see
        // `NotchState.windowInsets`). Toggling this from a timer used to drop
        // clicks that landed between ticks.
        ignoresMouseEvents = false

        // No traffic lights, no title, no animations on show/hide.
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The panel's content view, and the thing that actually accepts dropped files.
///
/// SwiftUI's `.dropDestination` was the obvious choice and it did not work here:
/// files dragged at the notch fell straight through to whatever was behind it.
/// Registering drag types on a plain `NSView` is the reliable path — AppKit
/// looks for the deepest *registered* view under the pointer, and this one is
/// the whole window, so it catches the drop wherever it lands rather than
/// depending on SwiftUI's hit testing inside a borderless non-activating panel.
///
/// The hosting view sits inside as a subview and registers nothing, so it can't
/// swallow the drag on the way past.
final class NotchDropView: NSView {

    weak var state: NotchState?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // `.URL` and `.string` are here because some sources advertise those
        // first; anything without a real file URL is refused in `draggingEntered`.
        registerForDraggedTypes([.fileURL, .URL, .string])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Deliberately permissive: say yes to everything on entry and only check
    /// for real file URLs at the drop.
    ///
    /// Some sources don't put a usable `public.file-url` on the pasteboard until
    /// the drop actually happens, so validating here would refuse the drag
    /// outright and there'd be no second chance — AppKit doesn't re-ask.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        state?.noteDragStage("entered")
        state?.beginExternalDrag()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        state?.noteDragStage("exited")
        state?.endExternalDrag(dropped: false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        state?.noteDragStage("preparing")
        return true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let found = urls(from: sender)
        state?.noteDragStage(found.isEmpty ? "dropped, no file URL" : "dropped \(found.count)")
        guard !found.isEmpty else { return false }
        state?.accept(urls: found)
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        state?.endExternalDrag(dropped: true)
    }

    private func urls(from sender: NSDraggingInfo) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let objects = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                           options: options)
        return (objects as? [URL]) ?? []
    }
}
