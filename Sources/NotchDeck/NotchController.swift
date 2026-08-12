import AppKit
import SwiftUI
import Combine

/// Owns the panel and keeps its geometry in sync with `NotchState`.
///
/// Clicks are handled by the window itself: the panel is always mouse-enabled,
/// and its collapsed frame hugs the notch exactly so it can't swallow menu bar
/// clicks. The pointer poll below exists only for hover-open and hover-close,
/// where a tick of latency is invisible.
final class NotchController {

    let state = NotchState()

    /// The other two surfaces. Both are independent panels; the controller owns
    /// them so they share the pointer poll and the single teardown path.
    private(set) lazy var radial = RadialMenuController(state: state)
    private(set) lazy var dashboard = DashboardController(state: state)
    private(set) lazy var dockDeck = DockDeckController(state: state, dock: state.dock)

    private var panel: NotchPanel?
    private var pollTimer: Timer?
    private var bag = Set<AnyCancellable>()
    private var lastAppliedFrame: NSRect = .zero
    private var shrinkWork: DispatchWorkItem?
    private var spaceHideWork: DispatchWorkItem?

    /// Suppression: the panel is hidden while Mission Control / Exposé owns the
    /// screen, or briefly during a Space transition.
    private var suppressedByExpose = false
    private var suppressedBySpaceChange = false
    private var suppressionStartedAt: Date?
    private var tickCount = 0
    private var escapeMonitor: Any?
    private var occlusionObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var wasPinned = false
    private var wasButtonDown = false
    private var dragPasteboardBaseline = 0

    /// Tripped if the Exposé heuristic ever misfires; once tripped we stop
    /// hiding for the rest of the session rather than risk an invisible notch.
    private var exposeDetectionDisabled = false

    // MARK: - Lifecycle

    func start() {
        buildPanel()
        state.start()

        // The radial menu is a hold gesture, so it needs both edges of the
        // hotkey. Everything else routes through `NotchState`.
        state.hotKeys.onAction = { [weak self] action in
            guard let self else { return }
            if action == .radial {
                guard Preferences.shared.radialMenu else { return }
                self.radial.show()
            } else {
                self.state.handleHotKey(action)
            }
        }
        state.hotKeys.onRelease = { [weak self] action in
            guard action == .radial else { return }
            self?.radial.hotKeyReleased()
        }

        state.onDashboardChange = { [weak self] in
            self?.dashboard.applyPreference()
            self?.dashboard.reposition()
        }
        state.onDockSurfacesChange = { [weak self] in
            guard let self else { return }
            self.state.syncOptionalServices()
            self.dockDeck.applyPreference()
        }

        dashboard.start()
        dockDeck.start()

        // DispatchQueue.main, not RunLoop.main: RunLoop delivery only happens in
        // the default run loop mode, so while the mouse is being tracked these
        // callbacks stall — the panel would visually expand but keep the
        // collapsed window frame until you let go. The main GCD queue drains in
        // every mode.
        state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.applyFrame() }
            .store(in: &bag)

        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            // Cheap rect comparison; guarantees the frame converges within one
            // tick no matter how the publisher above is scheduled.
            self.applyFrame()
            self.pollPointer()
            self.updateKeyWindow()
            self.tickCount += 1
            // Window-list inspection is not free; 5 Hz is plenty.
            if self.tickCount % 4 == 0 { self.updateExposeSuppression() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        // Escape closes the notch — except in the Terminal tab, where Escape
        // belongs to whatever you're running (vim, less, a TUI…).
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  event.keyCode == 53,
                  self.state.mode == .open,
                  self.state.tab != .terminal
            else { return event }
            self.state.close()
            return nil
        }

        // A Space swipe slides everything sideways except all-Spaces windows,
        // so blink the panel out for the length of the transition.
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.blinkForSpaceChange()
        }
    }

    func stop() {
        pollTimer?.invalidate()
        pollTimer = nil
        shrinkWork?.cancel()
        shrinkWork = nil
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        if let spaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver)
            self.spaceObserver = nil
        }
        radial.hide()
        dashboard.stop()
        dockDeck.stop()
        bag.removeAll()
        state.stop()
        panel?.orderOut(nil)
    }

    /// The Terminal and Claude tabs need real keyboard focus, so the panel has
    /// to become key while they're showing.
    ///
    /// This only fires on the *transition* into a pinned tab. An earlier
    /// version re-evaluated every tick and ordered the window out and back in
    /// to give key status up — which tore down the window's event tracking
    /// 20 times a second and ate clicks on the notch. Letting key status lapse
    /// naturally (the next window you click becomes key) is both simpler and
    /// correct.
    private func updateKeyWindow() {
        guard let panel, !suppressedByExpose, !suppressedBySpaceChange else { return }

        let pinned = state.isPinned
        defer { wasPinned = pinned }

        guard pinned, !wasPinned, !panel.isKeyWindow else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    // MARK: - Panel

    private func buildPanel() {
        let size = state.windowSize
        let screen = state.metrics.screenFrame
        let frame = NSRect(x: (screen.midX - size.width / 2).rounded(),
                           y: (screen.maxY - size.height).rounded(),
                           width: size.width.rounded(),
                           height: size.height.rounded())

        let panel = NotchPanel(contentRect: frame)

        // The drop view is the content view and the hosting view lives inside
        // it, so dragged files hit AppKit's registered destination before
        // SwiftUI ever sees them.
        let dropView = NotchDropView(frame: NSRect(origin: .zero, size: frame.size))
        dropView.state = state
        dropView.autoresizingMask = [.width, .height]

        let root = NotchRootView(state: state, prefs: state.prefs)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = dropView.bounds
        hosting.autoresizingMask = [.width, .height]

        // `NSHostingView` registers a broad set of dragged types whether or not
        // the SwiftUI tree uses them. AppKit hands a drag to the *deepest*
        // registered view under the pointer and does not walk back up if that
        // view declines — so the hosting view was quietly eating every drop
        // before `NotchDropView` underneath ever saw it.
        hosting.unregisterDraggedTypes()

        dropView.addSubview(hosting)

        panel.contentView = dropView
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()

        self.panel = panel
        self.lastAppliedFrame = frame

        // Repeating animations (the collapsed audio bars) check this. A
        // `repeatForever` animation on a window nobody can see still drives a
        // redraw every frame, which is pure battery drain.
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel] _ in
            guard let self, let panel else { return }
            let visible = panel.occlusionState.contains(.visible)
            if self.state.isVisible != visible { self.state.isVisible = visible }
        }
    }

    /// Rebuild geometry after a display change (docking, resolution, sidecar…).
    func relayout() {
        state.refreshMetrics()
        applyFrame()
    }

    /// Grow the window immediately so the SwiftUI expansion is never clipped,
    /// but wait for the collapse animation to finish before shrinking it.
    private func applyFrame() {
        guard let panel else { return }
        let size = state.windowSize
        let screen = state.metrics.screenFrame
        let frame = NSRect(x: (screen.midX - size.width / 2).rounded(),
                           y: (screen.maxY - size.height).rounded(),
                           width: size.width.rounded(),
                           height: size.height.rounded())

        guard frame != lastAppliedFrame else { return }

        let shrinking = frame.width < lastAppliedFrame.width || frame.height < lastAppliedFrame.height
        lastAppliedFrame = frame

        shrinkWork?.cancel()
        shrinkWork = nil

        guard shrinking else {
            panel.setFrame(frame, display: true)
            return
        }

        let work = DispatchWorkItem { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.shrinkWork = nil
            // Only shrink if the target has not changed in the meantime.
            if self.lastAppliedFrame == frame {
                panel.setFrame(frame, display: true)
            }
        }
        shrinkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34, execute: work)
    }

    // MARK: - Pointer

    // MARK: - Telling a file drag from a window drag

    /// Types that mean "there are files on this drag".
    private static let fileDragTypes: Set<String> = [
        NSPasteboard.PasteboardType.fileURL.rawValue,
        "public.file-url",
        "NSFilenamesPboardType",
        "com.apple.pasteboard.promised-file-url",
        "com.apple.pasteboard.promised-file-content-type"
    ]

    /// A held mouse button means nothing on its own — dragging a window, a
    /// selection, or a scrollbar all look identical from `pressedMouseButtons`.
    ///
    /// The drag pasteboard is the tell. AppKit writes to it when a *drag
    /// session* begins, and moving a window doesn't. So the baseline change
    /// count is captured the moment the button goes down, and anything that
    /// bumps it afterwards is a genuine drag whose types we can inspect.
    private func trackDragSession(buttonDown: Bool) {
        guard buttonDown != wasButtonDown else { return }
        wasButtonDown = buttonDown
        if buttonDown {
            dragPasteboardBaseline = NSPasteboard(name: .drag).changeCount
        }
    }

    private var isDraggingFiles: Bool {
        let pasteboard = NSPasteboard(name: .drag)
        // Unchanged since button-down: no drag session started, so this is a
        // window being moved rather than something being dragged.
        guard pasteboard.changeCount != dragPasteboardBaseline else { return false }
        guard let types = pasteboard.types else { return false }
        return types.contains { Self.fileDragTypes.contains($0.rawValue) }
    }

    /// Hover only. Clicks are never routed through here — the window's own hit
    /// testing handles those, which is why the collapsed frame hugs the notch.
    ///
    /// The previous version flipped `ignoresMouseEvents` from this poll, which
    /// meant a click landing in the 50 ms before the next tick fell straight
    /// through the panel. That was the intermittent "clicking doesn't open it".
    private func pollPointer() {
        let location = NSEvent.mouseLocation
        let dragging = (NSEvent.pressedMouseButtons & 1) != 0

        // The wheel picks by direction, not by clicking, so it just reads the
        // pointer off the same poll everything else uses.
        if radial.isVisible {
            radial.updatePointer(location)
            return
        }

        // Dock surfaces share the same poll rather than adding timers.
        if tickCount % 4 == 0 { dockDeck.reposition() }

        trackDragSession(buttonDown: dragging)

        // A file drag needs the panel to already be big by the time it arrives:
        // collapsed, the window hugs the notch, and AppKit only offers a drop to
        // a window the pointer is over. So approaching with a file expands it
        // first.
        //
        // Both conditions matter. `isDraggingFiles` excludes window drags —
        // grabbing a Chrome window by its tab strip holds the button down near
        // the top of the screen and used to pop the notch open every time. And
        // the zone is deliberately tight, roughly the notch plus a thumb's
        // width, rather than the 680pt strip it started as.
        if dragging, isDraggingFiles, state.mode != .open {
            let screen = state.metrics.screenFrame
            let width = state.metrics.notchWidth + 150
            let approach = CGRect(x: screen.midX - width / 2,
                                  y: screen.maxY - 95,
                                  width: width,
                                  height: 95)
            if approach.contains(location) {
                state.pointerEntered(dragging: true)
                return
            }
        }

        if state.hitRect.contains(location) {
            // `dragging:` overrides the open-on-hover preference, so it has to
            // mean "carrying files" — not merely "a button is down".
            state.pointerEntered(dragging: dragging && isDraggingFiles)
        } else {
            state.pointerExited()
        }
    }

    // MARK: - Mission Control / Exposé suppression

    /// Mission Control and App Exposé are drawn by the Dock as one screen-sized
    /// window. Spotting that is more reliable than watching the frontmost app,
    /// which also flips to the Dock on an ordinary Dock click.
    /// Requires *both* signals, because either one alone gives false positives:
    /// the Dock owns other full-screen windows, and it becomes frontmost on an
    /// ordinary Dock click. Mission Control and App Exposé satisfy both.
    private func dockIsCoveringScreen() -> Bool {
        guard !exposeDetectionDisabled,
              Preferences.shared.hideDuringMissionControl,
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.dock"
        else { return false }

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        let screen = state.metrics.screenFrame
        let screenArea = screen.width * screen.height
        guard screenArea > 0 else { return false }

        for window in windows {
            guard (window[kCGWindowOwnerName as String] as? String) == "Dock",
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }

            if rect.width * rect.height > screenArea * 0.8 { return true }
        }
        return false
    }

    private func updateExposeSuppression() {
        // Safety valve. Mission Control never lasts 20 seconds; if we think it
        // does, the heuristic is wrong on this machine — give up on it entirely
        // rather than leave the notch invisible.
        if suppressedByExpose,
           let started = suppressionStartedAt,
           Date().timeIntervalSince(started) > 20 {
            exposeDetectionDisabled = true
            suppressedByExpose = false
            suppressionStartedAt = nil
            applyVisibility()
            return
        }

        let covering = dockIsCoveringScreen()
        guard covering != suppressedByExpose else { return }
        suppressedByExpose = covering
        suppressionStartedAt = covering ? Date() : nil
        applyVisibility()
    }

    private func blinkForSpaceChange() {
        spaceHideWork?.cancel()
        suppressedBySpaceChange = true
        applyVisibility()

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.spaceHideWork = nil
            self.suppressedBySpaceChange = false
            self.applyVisibility()
        }
        spaceHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
    }

    private func applyVisibility() {
        guard let panel else { return }
        if suppressedByExpose || suppressedBySpaceChange {
            panel.orderOut(nil)
            if state.isVisible { state.isVisible = false }
        } else if !panel.isVisible {
            panel.orderFrontRegardless()
            if !state.isVisible { state.isVisible = true }
        }
    }

    /// Escape hatch from the menu bar: clear every suppression and put the
    /// panel back on screen.
    func forceVisible() {
        spaceHideWork?.cancel()
        spaceHideWork = nil
        suppressedByExpose = false
        suppressedBySpaceChange = false
        suppressionStartedAt = nil
        applyVisibility()
    }

    // MARK: - Actions

    func toggle() {
        state.toggle()
    }

    func flashFiles(_ count: Int) {
        state.showHUD(.droppedFiles(count: count))
    }
}
