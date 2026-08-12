import AppKit
import Combine

/// User-tunable behaviour, persisted in UserDefaults.
final class Preferences: ObservableObject {
    static let shared = Preferences()

    private let defaults = UserDefaults.standard

    @Published var openOnHover: Bool {
        didSet { defaults.set(openOnHover, forKey: Keys.openOnHover) }
    }

    /// Seconds the pointer must rest on the notch before it expands.
    @Published var hoverDelay: Double {
        didSet { defaults.set(hoverDelay, forKey: Keys.hoverDelay) }
    }

    /// Seconds the notch stays open after the pointer leaves.
    ///
    /// Generous on purpose: a short grace period means brushing past the edge
    /// of the panel while reaching for something snaps it shut mid-reach.
    @Published var closeDelay: Double {
        didSet { defaults.set(closeDelay, forKey: Keys.closeDelay) }
    }

    /// Show the charging HUD when power is connected/disconnected.
    @Published var batteryHUD: Bool {
        didSet { defaults.set(batteryHUD, forKey: Keys.batteryHUD) }
    }

    /// Show album art + audio bars flanking the notch while music plays.
    @Published var liveMediaPeek: Bool {
        didSet { defaults.set(liveMediaPeek, forKey: Keys.liveMediaPeek) }
    }

    /// Poll AirPods / mouse / keyboard battery and warn when one runs low.
    @Published var deviceBatteryAlerts: Bool {
        didSet { defaults.set(deviceBatteryAlerts, forKey: Keys.deviceBatteryAlerts) }
    }

    /// Hide the panel while Mission Control / App Exposé is on screen. Detection
    /// is a heuristic, so this is exposed as a switch you can flip off.
    @Published var hideDuringMissionControl: Bool {
        didSet { defaults.set(hideDuringMissionControl, forKey: Keys.hideDuringMissionControl) }
    }

    /// Record everything you copy so it can be searched later.
    @Published var clipboardHistory: Bool {
        didSet { defaults.set(clipboardHistory, forKey: Keys.clipboardHistory) }
    }

    /// Restore a per-device volume level when the output device changes.
    @Published var rememberVolumePerDevice: Bool {
        didSet { defaults.set(rememberVolumePerDevice, forKey: Keys.rememberVolumePerDevice) }
    }

    /// Brief HUD naming the new output device when it switches. This is *not*
    /// the volume HUD — NotchDeck deliberately doesn't draw one of those, since
    /// macOS already has a perfectly good one and two is worse than one.
    @Published var audioDeviceHUD: Bool {
        didSet { defaults.set(audioDeviceHUD, forKey: Keys.audioDeviceHUD) }
    }

    /// Stay silent while a Focus / Do Not Disturb is on.
    @Published var respectFocus: Bool {
        didSet { defaults.set(respectFocus, forKey: Keys.respectFocus) }
    }

    /// Corner roundness of the expanded panel.
    ///
    /// Adjustable rather than hardcoded because Apple keeps moving: Tahoe made
    /// window corner radii depend on window contents, and macOS 27 reverts to
    /// fixed radii. There is no public API for "the system corner radius", so
    /// the honest answer is a slider that lets this match whatever macOS is
    /// doing this year.
    @Published var cornerRoundness: Double {
        didSet { defaults.set(cornerRoundness, forKey: Keys.cornerRoundness) }
    }

    /// Draw the expanded body as blurred material instead of solid black, so it
    /// picks up the system's Liquid Glass look. Ignored when Reduce
    /// Transparency is on.
    @Published var translucentBody: Bool {
        didSet { defaults.set(translucentBody, forKey: Keys.translucentBody) }
    }

    /// Drive the audio bars from a real Core Audio tap instead of a canned
    /// animation. Falls back automatically if the tap can't be created.
    @Published var realVisualizer: Bool {
        didSet { defaults.set(realVisualizer, forKey: Keys.realVisualizer) }
    }

    /// Show the next meeting's countdown in the collapsed notch.
    @Published var calendarPeek: Bool {
        didSet { defaults.set(calendarPeek, forKey: Keys.calendarPeek) }
    }

    /// Show the desktop widget panel (above the wallpaper, behind windows).
    @Published var desktopDashboard: Bool {
        didSet { defaults.set(desktopDashboard, forKey: Keys.desktopDashboard) }
    }

    @Published var dashboardCornerRaw: String {
        didSet { defaults.set(dashboardCornerRaw, forKey: Keys.dashboardCorner) }
    }

    var dashboardCorner: DashboardController.Corner {
        get { DashboardController.Corner(rawValue: dashboardCornerRaw) ?? .topRight }
        set { dashboardCornerRaw = newValue.rawValue }
    }

    /// Hold-to-summon wheel of actions around the pointer.
    @Published var radialMenu: Bool {
        didSet { defaults.set(radialMenu, forKey: Keys.radialMenu) }
    }

    /// The companion strip that splits off from the Dock.
    @Published var dockDeck: Bool {
        didSet { defaults.set(dockDeck, forKey: Keys.dockDeck) }
    }

    /// Check GitHub Releases for a newer version, once a day, on launch.
    ///
    /// This is the only unsolicited network request the app makes, so it gets
    /// its own switch rather than being buried in a general "improve the app"
    /// setting. Off means off: no request is issued at all.
    @Published var checkForUpdates: Bool {
        didSet { defaults.set(checkForUpdates, forKey: Keys.checkForUpdates) }
    }

    /// Whether the first-run setup window has been through once. Stored rather
    /// than inferred from anything else so that reinstalling over the top keeps
    /// your answer — nobody wants the welcome screen after every rebuild.
    @Published var hasCompletedSetup: Bool {
        didSet { defaults.set(hasCompletedSetup, forKey: Keys.hasCompletedSetup) }
    }

    /// Require Touch ID (or password / Apple Watch) to see clipboard history.
    @Published var lockClipboard: Bool {
        didSet { defaults.set(lockClipboard, forKey: Keys.lockClipboard) }
    }

    private enum Keys {
        static let openOnHover = "openOnHover"
        static let hoverDelay = "hoverDelay"
        static let closeDelay = "closeDelay"
        static let batteryHUD = "batteryHUD"
        static let liveMediaPeek = "liveMediaPeek"
        static let deviceBatteryAlerts = "deviceBatteryAlerts"
        static let hideDuringMissionControl = "hideDuringMissionControl"
        static let clipboardHistory = "clipboardHistory"
        static let rememberVolumePerDevice = "rememberVolumePerDevice"
        static let audioDeviceHUD = "audioDeviceHUD"
        static let respectFocus = "respectFocus"
        static let lockClipboard = "lockClipboard"
        static let cornerRoundness = "cornerRoundness"
        static let translucentBody = "translucentBody"
        static let realVisualizer = "realVisualizer"
        static let calendarPeek = "calendarPeek"
        static let desktopDashboard = "desktopDashboard"
        static let dashboardCorner = "dashboardCorner"
        static let radialMenu = "radialMenu"
        static let dockDeck = "dockDeck"
        static let hasCompletedSetup = "hasCompletedSetup"
        static let checkForUpdates = "checkForUpdates"
    }

    /// Reduce Transparency is an accessibility setting; honouring it is not
    /// optional, so the material style is suppressed when it's on.
    var usesTranslucentBody: Bool {
        translucentBody && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    private init() {
        defaults.register(defaults: [
            Keys.openOnHover: true,
            Keys.hoverDelay: 0.28,
            Keys.closeDelay: 2.5,
            Keys.batteryHUD: true,
            Keys.liveMediaPeek: true,
            Keys.deviceBatteryAlerts: true,
            Keys.hideDuringMissionControl: true,
            Keys.clipboardHistory: true,
            Keys.rememberVolumePerDevice: true,
            Keys.audioDeviceHUD: true,
            Keys.respectFocus: true,
            Keys.lockClipboard: false,
            Keys.cornerRoundness: 26.0,
            Keys.translucentBody: false,
            Keys.realVisualizer: true,
            Keys.calendarPeek: true,
            Keys.desktopDashboard: false,
            Keys.dashboardCorner: "topRight",
            Keys.radialMenu: true,
            Keys.dockDeck: false,
            Keys.hasCompletedSetup: false,
            Keys.checkForUpdates: true
        ])
        openOnHover = defaults.bool(forKey: Keys.openOnHover)
        hoverDelay = defaults.double(forKey: Keys.hoverDelay)
        closeDelay = defaults.double(forKey: Keys.closeDelay)
        batteryHUD = defaults.bool(forKey: Keys.batteryHUD)
        liveMediaPeek = defaults.bool(forKey: Keys.liveMediaPeek)
        deviceBatteryAlerts = defaults.bool(forKey: Keys.deviceBatteryAlerts)
        hideDuringMissionControl = defaults.bool(forKey: Keys.hideDuringMissionControl)
        clipboardHistory = defaults.bool(forKey: Keys.clipboardHistory)
        rememberVolumePerDevice = defaults.bool(forKey: Keys.rememberVolumePerDevice)
        audioDeviceHUD = defaults.bool(forKey: Keys.audioDeviceHUD)
        respectFocus = defaults.bool(forKey: Keys.respectFocus)
        lockClipboard = defaults.bool(forKey: Keys.lockClipboard)
        cornerRoundness = defaults.double(forKey: Keys.cornerRoundness)
        translucentBody = defaults.bool(forKey: Keys.translucentBody)
        realVisualizer = defaults.bool(forKey: Keys.realVisualizer)
        calendarPeek = defaults.bool(forKey: Keys.calendarPeek)
        desktopDashboard = defaults.bool(forKey: Keys.desktopDashboard)
        dashboardCornerRaw = defaults.string(forKey: Keys.dashboardCorner) ?? "topRight"
        radialMenu = defaults.bool(forKey: Keys.radialMenu)
        dockDeck = defaults.bool(forKey: Keys.dockDeck)
        hasCompletedSetup = defaults.bool(forKey: Keys.hasCompletedSetup)
        checkForUpdates = defaults.bool(forKey: Keys.checkForUpdates)
    }
}
