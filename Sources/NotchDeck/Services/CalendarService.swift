import AppKit
import EventKit
import Combine

/// Next meeting, counting down where you can't miss it.
///
/// The useful part isn't the agenda list — Calendar already has one — it's the
/// countdown in the collapsed notch and the fact that the join link is one
/// click away instead of buried in an invite.
final class CalendarService: ObservableObject {

    struct Meeting: Identifiable, Equatable {
        let id: String
        let title: String
        let start: Date
        let end: Date
        let location: String?
        let calendarColour: NSColor?
        let joinURL: URL?
        let isAllDay: Bool

        var isRunning: Bool {
            let now = Date()
            return now >= start && now < end
        }

        var minutesUntilStart: Int {
            Int((start.timeIntervalSinceNow / 60).rounded())
        }

        /// "in 12m", "now", "in 2h 5m"
        var countdown: String {
            if isRunning { return "now" }
            let seconds = Int(start.timeIntervalSinceNow)
            guard seconds > 0 else { return "now" }
            let minutes = seconds / 60
            if minutes < 60 { return "in \(max(minutes, 1))m" }
            let hours = minutes / 60
            let remainder = minutes % 60
            return remainder == 0 ? "in \(hours)h" : "in \(hours)h \(remainder)m"
        }

        var timeRange: String {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return "\(formatter.string(from: start))–\(formatter.string(from: end))"
        }
    }

    enum Access: Equatable {
        case unknown, granted, denied, notDetermined
    }

    @Published private(set) var meetings: [Meeting] = []
    @Published private(set) var access: Access = .unknown

    /// The one worth interrupting you about: starting soon, or running now.
    @Published private(set) var imminent: Meeting?

    /// How far ahead the collapsed notch starts caring.
    private let peekWindow: TimeInterval = 15 * 60

    private let store = EKEventStore()
    private var timer: Timer?
    private var changeObserver: NSObjectProtocol?

    // MARK: - Lifecycle

    func start() {
        guard timer == nil else { return }
        refreshAccess()

        // A minute is plenty — the countdown text only changes at that
        // granularity, and EventKit pushes a notification on any real edit.
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            self?.reload()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        changeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            self?.reload()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let changeObserver {
            NotificationCenter.default.removeObserver(changeObserver)
            self.changeObserver = nil
        }
    }

    // MARK: - Access

    func refreshAccess() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess:
            access = .granted
            reload()
        case .denied, .restricted, .writeOnly:
            access = .denied
        case .notDetermined:
            access = .notDetermined
        @unknown default:
            access = .unknown
        }
    }

    func requestAccess() {
        store.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.access = granted ? .granted : .denied
                if granted { self.reload() }
            }
        }
    }

    func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Loading

    func reload() {
        guard access == .granted else { return }

        let now = Date()
        let horizon = Calendar.current.date(byAdding: .hour, value: 18, to: now) ?? now
        let predicate = store.predicateForEvents(withStart: now.addingTimeInterval(-3600),
                                                 end: horizon,
                                                 calendars: nil)

        let loaded = store.events(matching: predicate)
            .filter { $0.endDate > now }
            .filter { $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .prefix(20)
            .map { event in
                Meeting(id: event.eventIdentifier ?? UUID().uuidString,
                        title: event.title ?? "Untitled",
                        start: event.startDate,
                        end: event.endDate,
                        location: event.location,
                        calendarColour: event.calendar?.color,
                        joinURL: Self.joinLink(for: event),
                        isAllDay: event.isAllDay)
            }

        meetings = Array(loaded)

        let candidate = meetings.first { meeting in
            guard !meeting.isAllDay else { return false }
            return meeting.isRunning || meeting.start.timeIntervalSinceNow <= peekWindow
        }
        if imminent != candidate { imminent = candidate }
    }

    func join(_ meeting: Meeting) {
        guard let url = meeting.joinURL else { return }
        NSWorkspace.shared.open(url)
    }

    func openInCalendar(_ meeting: Meeting) {
        // Calendar registers this scheme; the date component is what it keys on.
        let seconds = Int(meeting.start.timeIntervalSinceReferenceDate)
        if let url = URL(string: "ical://ekevent/\(seconds)?method=show&options=more") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Join links

    private static let meetingHosts = [
        "zoom.us", "meet.google.com", "teams.microsoft.com", "teams.live.com",
        "webex.com", "whereby.com", "chime.aws", "bluejeans.com", "around.co",
        "gather.town", "discord.gg", "slack.com"
    ]

    /// Invites put the link in whichever field the organiser felt like, so look
    /// in all of them and take the first thing that resembles a meeting room.
    private static func joinLink(for event: EKEvent) -> URL? {
        if let url = event.url, isMeetingLink(url) { return url }

        let haystacks = [event.location, event.notes].compactMap { $0 }
        for text in haystacks {
            if let url = firstMeetingURL(in: text) { return url }
        }

        // Fall back to any URL at all on the event.
        return event.url
    }

    private static func isMeetingLink(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return meetingHosts.contains { host.contains($0) }
    }

    private static func firstMeetingURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, range: range) {
            guard let url = match.url, isMeetingLink(url) else { continue }
            return url
        }
        return nil
    }
}
