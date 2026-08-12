import AppKit
import Combine
import SwiftUI

enum NotchMode: Equatable {
    /// Collapsed to (roughly) the size of the physical notch.
    case closed
    /// A short-lived pill hanging below the notch.
    case hud
    /// Fully expanded control surface.
    case open
}

enum NotchTab: String, CaseIterable, Identifiable {
    case media, calendar, clipboard, shelf, stats, desk, terminal, claude
    var id: String { rawValue }

    var title: String {
        switch self {
        case .media: return "Media"
        case .calendar: return "Cal"
        case .clipboard: return "Clips"
        case .shelf: return "Shelf"
        case .stats: return "Stats"
        case .desk: return "Desk"
        case .terminal: return "Term"
        case .claude: return "Claude"
        }
    }

    var symbol: String {
        switch self {
        case .media: return "music.note"
        case .calendar: return "calendar"
        case .clipboard: return "doc.on.clipboard"
        case .shelf: return "tray.full"
        case .stats: return "chart.bar.xaxis"
        case .desk: return "switch.2"
        case .terminal: return "terminal"
        case .claude: return "sparkle"
        }
    }

    /// Tabs that own the keyboard shouldn't vanish when the pointer wanders off.
    var keepsFocus: Bool {
        // Desk is here for the hotkey recorder, which needs key events — and a
        // settings pane collapsing while you click switches was annoying anyway.
        self == .terminal || self == .claude || self == .clipboard || self == .desk
    }

    var wantsWideLayout: Bool {
        self == .terminal || self == .claude || self == .clipboard
            || self == .desk || self == .calendar
    }

    var expandedHeight: CGFloat {
        switch self {
        case .terminal: return Layout.terminalHeight
        case .claude: return Layout.claudeHeight
        case .clipboard: return Layout.clipboardHeight
        case .calendar: return Layout.clipboardHeight
        case .desk: return Layout.deskHeight
        default: return Layout.openHeight
        }
    }
}

/// What the HUD is currently showing.
enum HUDPayload: Equatable {
    case none
    case charging(percent: Int, plugged: Bool)
    case droppedFiles(count: Int)
    case deviceBattery(name: String, percent: Int, symbol: String)
    case audioDevice(name: String, level: Double, restored: Bool)
}

enum CollapsedPeek: Equatable {
    case none
    case media
    case meeting(CalendarService.Meeting)
}

/// Central observable state for the notch surface.
final class NotchState: ObservableObject {

    @Published var mode: NotchMode = .closed {
        didSet { updateActiveServices() }
    }
    @Published var tab: NotchTab = .media {
        didSet { updateActiveServices() }
    }
    @Published var metrics: NotchMetrics = .current()
    @Published var isDropTargeted: Bool = false
    @Published var dragStage: String?

    /// Set by `DashboardController`; the desktop widgets need live metrics.
    @Published var dashboardVisible: Bool = false {
        didSet { updateActiveServices() }
    }
    @Published var hudPayload: HUDPayload = .none

    /// False when the panel is hidden or fully covered. Repeating animations
    /// check this — a `repeatForever` audio bar redrawing a window nobody can
    /// see is pure battery drain.
    @Published var isVisible: Bool = true {
        didSet { updateActiveServices() }
    }

    let media = MediaService()
    let battery = BatteryService()
    let stats = StatsService()
    let shelf = ShelfService()
    let terminal = TerminalSession()
    let claude = ClaudeService()
    let clipboard = ClipboardService()
    let bluetooth = BluetoothService()
    let audioRouting = AudioRoutingService()
    let focus = FocusService()
    let systemActions = SystemActionsService()
    let loginItem = LoginItemService()
    let biometrics = BiometricService()
    let hotKeys = HotKeyService()
    let calendar = CalendarService()
    let audioTap = AudioTapService()
    let imageConvert = ImageConvertService()
    let displays = DisplayProfileService()
    let dock = DockService()
    let downloads = DownloadsService()
    let prefs = Preferences.shared

    private var openWork: DispatchWorkItem?
    private var closeWork: DispatchWorkItem?
    private var hudWork: DispatchWorkItem?
    private var bag = Set<AnyCancellable>()

    /// True between `draggingEntered` and the end of the drag.
    private(set) var externalDragActive = false

    /// Set by `NotchController` so the Desk tab can apply dashboard settings
    /// without the views needing to know a controller exists.
    var onDashboardChange: () -> Void = {}

    /// The one spring everything uses, so nothing feels out of step.
    /// Kept as an alias so the existing call sites keep reading naturally,
    /// but the definition now lives in `Motion` — which means they all pick up
    /// Reduce Motion without each one having to remember to check.
    static var transition: Animation { Motion.panel }

    // MARK: - Lifecycle

    func start() {
        media.start()
        battery.start()
        focus.start()
        audioRouting.start()

        hotKeys.onAction = { [weak self] action in
            self?.handleHotKey(action)
        }
        hotKeys.start()
        calendar.start()
        displays.start()
        if prefs.dockDeck { dock.start() }

        if prefs.clipboardHistory { clipboard.start() }
        if prefs.deviceBatteryAlerts {
            bluetooth.start()
            wireBluetooth()
        }

        audioRouting.onDeviceChanged = { [weak self] name, level, restored in
            guard let self, self.prefs.audioDeviceHUD else { return }
            self.showHUD(.audioDevice(name: name, level: Double(level), restored: restored),
                         duration: 2.0)
        }

        // Re-publish nested service changes so the window can resize when, say,
        // music starts playing and the collapsed body needs to widen.
        media.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self else { return }
                self.objectWillChange.send()
                self.updateActiveServices()
            }
            .store(in: &bag)

        calendar.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &bag)

        battery.$pluggedIn
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] plugged in
                guard let self, self.prefs.batteryHUD else { return }
                self.showHUD(.charging(percent: self.battery.percent, plugged: plugged))
            }
            .store(in: &bag)

        updateActiveServices()
    }

    func stop() {
        media.stop()
        battery.stop()
        stats.stop()
        bluetooth.stop()
        audioRouting.stop()
        focus.stop()
        clipboard.stop()
        terminal.terminate()
        claude.cancel()
        hotKeys.stop()
        calendar.stop()
        displays.stop()
        audioTap.stop()
        dock.stop()
        downloads.stop()
    }

    private func wireBluetooth() {
        bluetooth.onLowBattery = { [weak self] device in
            self?.showHUD(.deviceBattery(name: device.name,
                                         percent: device.lowestPercent,
                                         symbol: device.kind.symbol),
                          duration: 4.0)
        }
    }

    /// Only run what's actually on screen.
    ///
    /// System metrics are the expensive ones — `host_statistics`, a full
    /// `getifaddrs` walk and a disk stat every 1.5s — and they're meaningless
    /// unless the Stats tab is in front of you. Same reasoning for the media
    /// scrubber: it only needs per-second precision while you can see it.
    private func updateActiveServices() {
        // The desktop dashboard shows the same meters, so it counts as a
        // reason to keep sampling even when the notch itself is shut.
        let needsStats = (mode == .open && tab == .stats) || dashboardVisible
        if needsStats { stats.start() } else { stats.stop() }

        media.detailedPolling = (mode == .open && tab == .media)

        // The visualiser taps system audio, so it only runs when the bars are
        // genuinely visible: music playing, panel not occluded, and either the
        // collapsed peek or the Media tab actually on screen.
        let barsVisible = isVisible
            && media.isPlaying
            && prefs.realVisualizer
            && ((mode == .closed && prefs.liveMediaPeek) || (mode == .open && tab == .media))

        if barsVisible { audioTap.start() } else { audioTap.stop() }
    }

    /// Turn optional subsystems on/off without a relaunch.
    func syncOptionalServices() {
        if prefs.deviceBatteryAlerts {
            bluetooth.start()
            wireBluetooth()
        } else {
            bluetooth.stop()
        }

        if prefs.clipboardHistory {
            clipboard.start()
        } else {
            clipboard.stop()
        }

        // Reading the Dock costs an Accessibility round-trip twice a second, so
        // it only runs if something actually needs the icon rectangles.
        if prefs.dockDeck {
            dock.start()
        } else {
            dock.stop()
        }
    }

    /// Set by `NotchController`, same pattern as the dashboard.
    var onDockSurfacesChange: () -> Void = {}

    // MARK: - Sizing

    /// The size of the drawn notch body (not counting the corner flares).
    var bodySize: CGSize {
        switch mode {
        case .closed:
            let width = metrics.notchWidth + (showsCollapsedPeek ? Layout.peekWidth * 2 : 6)
            return CGSize(width: width, height: metrics.notchHeight)
        case .hud:
            return CGSize(width: metrics.notchWidth + Layout.peekWidth * 2 + 40,
                          height: metrics.notchHeight + Layout.hudExtraHeight)
        case .open:
            return CGSize(width: tab.wantsWideLayout ? Layout.wideWidth : Layout.openWidth,
                          height: tab.expandedHeight)
        }
    }

    /// A meeting about to start outranks music: it's the thing with a deadline.
    var collapsedPeek: CollapsedPeek {
        if prefs.calendarPeek, let meeting = calendar.imminent {
            return .meeting(meeting)
        }
        if prefs.liveMediaPeek, media.available {
            return .media
        }
        return .none
    }

    var showsCollapsedPeek: Bool {
        if case .none = collapsedPeek { return false }
        return true
    }

    /// Slack around the drawn body, so shadows and springy overshoot aren't
    /// clipped by the window edge.
    ///
    /// Zero while collapsed, and that is load-bearing: the panel accepts mouse
    /// events across its whole frame (there is no per-region way to make a
    /// window click-through), so the collapsed frame must hug the notch exactly.
    /// Anything wider would start eating menu bar clicks.
    var windowInsets: (horizontal: CGFloat, bottom: CGFloat) {
        switch mode {
        case .closed: return (0, 0)
        case .hud, .open: return (Layout.windowPadding, Layout.windowPadding)
        }
    }

    var windowSize: CGSize {
        let body = bodySize
        let insets = windowInsets
        return CGSize(width: body.width + Layout.flare * 2 + insets.horizontal * 2,
                      height: body.height + insets.bottom)
    }

    /// Used for hover open/close decisions only — clicks are handled natively by
    /// the window, so nothing here can drop one.
    var hitRect: CGRect {
        let body = bodySize
        let screen = metrics.screenFrame
        // A little slack below and to the sides makes hovering less fussy, and
        // the top is extended past the screen edge because the pointer can sit
        // exactly on `screen.maxY`, which `CGRect.contains` treats as outside.
        let slop: CGFloat = mode == .open ? 0 : 5
        return CGRect(x: screen.midX - body.width / 2 - Layout.flare - slop,
                      y: screen.maxY - body.height - slop,
                      width: body.width + Layout.flare * 2 + slop * 2,
                      height: body.height + slop + 4)
    }

    /// True while a tab that owns the keyboard is showing.
    ///
    /// This decides whether the panel takes key-window status so typing reaches
    /// it — and *only* that. It used to also veto auto-close, which meant the
    /// Terminal, Claude, Clipboard and Desk tabs stayed open until you found
    /// the close button. Protecting someone mid-sentence was the intent, but in
    /// practice you leave the notch because you're done, and a panel that
    /// ignores that is a panel you have to fight. Moving the pointer away now
    /// closes every tab alike.
    var isPinned: Bool {
        mode == .open && tab.keepsFocus
    }

    // MARK: - Hover / open-close

    func pointerEntered(dragging: Bool) {
        closeWork?.cancel(); closeWork = nil
        guard mode != .open else { return }
        guard prefs.openOnHover || dragging else { return }
        guard openWork == nil else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.openWork = nil
            if dragging { self.tab = .shelf }
            self.setMode(.open)
        }
        openWork = work
        let delay = dragging ? 0.05 : prefs.hoverDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func pointerExited() {
        openWork?.cancel(); openWork = nil
        guard !externalDragActive else { return }
        guard mode == .open else { return }
        guard closeWork == nil else { return }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.closeWork = nil
            self.setMode(.closed)
        }
        closeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + prefs.closeDelay, execute: work)
    }

    func toggle() {
        cancelPendingTransitions()
        setMode(mode == .open ? .closed : .open)
    }

    func close() {
        cancelPendingTransitions()
        setMode(.closed)
    }

    func open(tab newTab: NotchTab) {
        cancelPendingTransitions()
        if tab != newTab {
            withAnimation(Self.transition) { tab = newTab }
        }
        setMode(.open)
    }

    func select(tab newTab: NotchTab) {
        guard tab != newTab else { return }
        withAnimation(Self.transition) { tab = newTab }
    }

    private func cancelPendingTransitions() {
        openWork?.cancel(); openWork = nil
        closeWork?.cancel(); closeWork = nil
    }

    private func setMode(_ new: NotchMode) {
        guard mode != new else { return }
        // Matches the view's own directional curves so the window frame and the
        // SwiftUI shape never travel on two different timings.
        withAnimation(new == .open ? Motion.panelOpen : Motion.panelClose) {
            mode = new
        }
        if new == .open { hudPayload = .none }
    }

    // MARK: - HUD

    func showHUD(_ payload: HUDPayload, duration: TimeInterval = 2.6) {
        guard mode != .open else { return }
        // Nothing transient should pop out of the notch while a Focus is on —
        // that's the whole point of turning one on.
        guard !focus.shouldSuppressInterruptions else { return }

        hudWork?.cancel()
        hudPayload = payload
        setMode(.hud)

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hudWork = nil
            if self.mode == .hud {
                self.hudPayload = .none
                self.setMode(.closed)
            }
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    // MARK: - Drops

    /// Last thing the drag machinery reported, shown in the Shelf pane.
    ///
    /// Drag-and-drop into a borderless panel has several places it can fail
    /// silently, and "it doesn't work" is impossible to act on. This turns it
    /// into "entered but never dropped", which is.
    func noteDragStage(_ stage: String) {
        dragStage = stage
        let snapshot = stage
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.dragStage == snapshot { self?.dragStage = nil }
        }
    }

    /// A drag has arrived over the panel. Open straight to the Shelf so there's
    /// a visible target to let go over, and keep it open until the drag ends —
    /// the hover logic would otherwise collapse the window mid-drag.
    func beginExternalDrag() {
        isDropTargeted = true
        externalDragActive = true
        cancelPendingTransitions()
        if mode != .open || tab != .shelf {
            open(tab: .shelf)
        }
    }

    func endExternalDrag(dropped: Bool) {
        isDropTargeted = false
        externalDragActive = false
        // A drop leaves the shelf open so you can see what landed; a cancelled
        // drag lets the normal hover rules take over again.
        if !dropped { pointerExited() }
    }

    func accept(urls: [URL]) {
        guard !urls.isEmpty else { return }
        shelf.add(urls)
        if mode == .open {
            select(tab: .shelf)
        } else {
            showHUD(.droppedFiles(count: urls.count))
        }
    }

    /// A hotkey for a tab you're already looking at should put it away again,
    /// the way every other toggle on the system behaves.
    func handleHotKey(_ action: HotKeyService.Action) {
        switch action {
        case .toggle: toggle()
        case .clipboard: toggleTab(.clipboard)
        case .claude: toggleTab(.claude)
        case .terminal: toggleTab(.terminal)
        case .desk: toggleTab(.desk)
        case .radial: break   // handled by RadialMenuController in the controller
        }
    }

    private func toggleTab(_ target: NotchTab) {
        if mode == .open && tab == target {
            close()
        } else {
            open(tab: target)
        }
    }

    /// Hand the Terminal tab the job of authenticating the CLI.
    func startClaudeLogin() {
        open(tab: .terminal)
        terminal.startIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
            self?.terminal.run(ClaudeService.loginCommand)
        }
    }

    func refreshMetrics() {
        let fresh = NotchMetrics.current()
        if fresh != metrics { metrics = fresh }
    }
}
