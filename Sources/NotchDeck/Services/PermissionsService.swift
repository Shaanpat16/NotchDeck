import AppKit
import EventKit
import ApplicationServices

/// One place that knows every permission NotchDeck can ask for.
///
/// These checks were previously scattered across the services that needed them,
/// each with its own banner and its own wording. That's fine while you're the
/// only user and you already know which switch lives in which pane. It is not
/// fine when someone else opens the app: macOS permissions are confusing enough
/// without four different explanations of four different System Settings panes.
///
/// A deliberate stance here: nothing is required. Every permission maps to a
/// specific feature, the app states plainly what it loses without it, and the
/// setup flow can be finished with none of them granted. Permissions requested
/// without a reason attached are how apps train people to click Allow blindly.
final class PermissionsService: ObservableObject {

    enum State: Equatable {
        case granted
        case denied
        /// Never asked, or asked and the answer isn't recorded yet.
        case notDetermined
        /// Can't tell, and saying "denied" would be a lie. Automation is the
        /// case that matters: with no media app running there is nothing to ask
        /// permission about, so the honest answer is "later".
        case unavailable(String)

        var isGranted: Bool { self == .granted }
    }

    enum Kind: String, CaseIterable, Identifiable {
        case accessibility
        case automation
        case calendar

        var id: String { rawValue }

        var title: String {
            switch self {
            case .accessibility:   return "Accessibility"
            case .automation:      return "Automation"
            case .calendar:        return "Calendar"
            }
        }

        /// What breaks without it, in terms of things the app visibly does —
        /// not in terms of the API being called.
        var purpose: String {
            switch self {
            case .accessibility:
                return "Read where your Dock icons are, so the split deck can sit flush against your Dock and follow it when it moves."
            case .automation:
                return "Control Music and Spotify — play, pause, skip, scrub. Track names and artwork already arrive without it."
            case .calendar:
                return "Show your next meeting in the collapsed notch and list today's agenda."
            }
        }

        /// Which features go dark. Shown when a permission is refused, so the
        /// consequence is concrete rather than a vague warning.
        var affects: String {
            switch self {
            case .accessibility:   return "The split deck beside your Dock"
            case .automation:      return "Playback controls"
            case .calendar:        return "Calendar peek, agenda"
            }
        }

        var symbol: String {
            switch self {
            case .accessibility:   return "hand.point.up.left"
            case .automation:      return "play.circle"
            case .calendar:        return "calendar"
            }
        }

        /// macOS only shows each of these prompts once per signing identity.
        /// After that the request call returns false immediately and the only
        /// route is System Settings — which is worth saying out loud, because
        /// "I clicked Allow and nothing happened" is otherwise baffling.
        var promptsOnlyOnce: Bool {
            switch self {
            case .accessibility:   return false  // opens Settings directly
            case .automation:      return true
            case .calendar:        return true
            }
        }

        /// Whether the running process has to restart before macOS will act on
        /// a newly granted permission.
        var needsRelaunch: Bool {
            switch self {
            case .accessibility:                   return true
            case .automation, .calendar:           return false
            }
        }

        fileprivate var settingsPane: String {
            switch self {
            case .accessibility:   return "Privacy_Accessibility"
            case .automation:      return "Privacy_Automation"
            case .calendar:        return "Privacy_Calendars"
            }
        }
    }

    @Published private(set) var states: [Kind: State] = [:]

    /// Automation state can only be answered by the media service, which knows
    /// whether a player is even running.
    private weak var media: MediaService?
    private weak var dock: DockService?

    init(media: MediaService? = nil, dock: DockService? = nil) {
        self.media = media
        self.dock = dock
        refresh()
    }

    // MARK: - Reading

    func state(_ kind: Kind) -> State { states[kind] ?? .notDetermined }

    /// Cheap enough to call on every window appearance and every tick of the
    /// setup flow — three of the four are simple in-process lookups.
    func refresh() {
        var next = states
        next[.accessibility] = AXIsProcessTrusted() ? .granted : .notDetermined
        next[.calendar] = calendarState()
        next[.automation] = automationState()
        if next != states { states = next }
    }

    private func calendarState() -> State {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:    return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notDetermined
        case .writeOnly:     return .denied
        @unknown default:    return .notDetermined
        }
    }

    private func automationState() -> State {
        guard let permission = media?.permission else { return .notDetermined }
        switch permission {
        case .granted:         return .granted
        case .denied:          return .denied
        case .noPlayerRunning: return .unavailable("Open Music or Spotify first — there's nothing to ask about until then")
        case .unknown, .notDetermined: return .notDetermined
        }
    }

    // MARK: - Requesting

    /// Asks, and falls back to opening the right Settings pane when macOS
    /// declines to show a prompt. That fallback is the important part: a button
    /// labelled "Allow" that silently does nothing is worse than no button.
    func request(_ kind: Kind, completion: (() -> Void)? = nil) {
        switch kind {
        case .accessibility:
            // This one shows Apple's own dialog with a button straight to the
            // right pane, so there's no need to open Settings separately.
            dock?.refreshTrust(prompting: true)
            after { self.refresh(); completion?() }

        case .automation:
            media?.checkPermission(prompting: true)
            after { self.refresh(); completion?() }

        case .calendar:
            EKEventStore().requestFullAccessToEvents { [weak self] _, _ in
                DispatchQueue.main.async {
                    self?.refresh()
                    completion?()
                }
            }
        }
    }

    func openSettings(for kind: Kind) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(kind.settingsPane)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Settings panes and system prompts resolve out of process, so re-read a
    /// beat later rather than immediately — an instant re-check always reports
    /// the old answer.
    private func after(_ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: block)
    }

    // MARK: - Relaunch

    /// Accessibility is only re-evaluated when a process starts, so granting it
    /// to a running app appears to do nothing until it restarts. Rather than
    /// explain that, offer the restart.
    var relaunchWouldHelp: Bool {
        Kind.allCases.contains { $0.needsRelaunch && state($0) == .granted && !liveValue(for: $0) }
    }

    /// The permission database says yes but the running process still behaves
    /// as though it were no.
    private func liveValue(for kind: Kind) -> Bool {
        switch kind {
        case .accessibility:   return dock?.trusted ?? AXIsProcessTrusted()
        default:               return true
        }
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; open -n \"\(path)\""]
        try? task.run()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            NSApp.terminate(nil)
        }
    }
}
