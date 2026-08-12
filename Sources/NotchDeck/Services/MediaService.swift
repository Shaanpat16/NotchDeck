import AppKit
import Combine
import CoreServices

/// Now-playing metadata and transport control.
///
/// Two sources, because neither alone is enough:
///
///  1. **Distributed notifications.** Music and Spotify broadcast track name,
///     artist, album, duration and play state on every change, to anyone
///     listening, with *no permission at all*. This is the primary source.
///  2. **AppleScript**, for the things notifications don't carry — playback
///     position, artwork, and the current state at launch (notifications only
///     fire on change, so without this the notch stays empty until you skip a
///     track). This needs Automation permission.
///
/// So if Automation is denied you still get the track, just no scrubber or
/// artwork. That degradation is deliberate.
///
/// AppleScript runs on the **main thread**. `NSAppleScript.executeAndReturnError`
/// sends an Apple event and waits for the reply, which needs a live run loop on
/// the calling thread — running it on a bare `DispatchQueue` worker silently
/// fails or hangs. That was the original "Apple Music doesn't work" bug.
final class MediaService: ObservableObject {

    // MARK: - Published state

    @Published private(set) var title: String = ""
    @Published private(set) var artist: String = ""
    @Published private(set) var album: String = ""
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var sourceName: String = ""
    @Published private(set) var permission: AutomationPermission = .unknown
    @Published private(set) var lastScriptError: String?

    var available: Bool { !title.isEmpty }

    var canScrub: Bool { permission == .granted && duration > 0 }

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(max(elapsed / duration, 0), 1)
    }

    // MARK: - Types

    enum AutomationPermission: Equatable {
        case unknown
        case granted
        case denied
        case notDetermined
        case noPlayerRunning

        var isUsable: Bool { self == .granted }

        var summary: String {
            switch self {
            case .unknown: return "Checking…"
            case .granted: return "Automation allowed"
            case .denied: return "Automation denied"
            case .notDetermined: return "Automation not granted yet"
            case .noPlayerRunning: return "No player running"
            }
        }
    }

    enum PlayerApp: CaseIterable {
        case music, spotify

        var bundleID: String {
            switch self {
            case .music: return "com.apple.Music"
            case .spotify: return "com.spotify.client"
            }
        }

        var appName: String {
            switch self {
            case .music: return "Music"
            case .spotify: return "Spotify"
            }
        }

        var notificationName: String {
            switch self {
            case .music: return "com.apple.Music.playerInfo"
            case .spotify: return "com.spotify.client.PlaybackStateChanged"
            }
        }

        var isSpotify: Bool { self == .spotify }
    }

    // MARK: - Private

    /// True only while the Media tab is actually on screen.
    ///
    /// AppleScript round-trips cost real milliseconds and the local scrubber
    /// tick causes a SwiftUI redraw every second, so both are gated: while the
    /// notch is collapsed we still get track changes for free over
    /// notifications, and only re-read the script every 30s to catch drift.
    var detailedPolling: Bool = false {
        didSet {
            guard detailedPolling, detailedPolling != oldValue else { return }
            // Deferred past the open animation: an AppleScript round-trip is
            // tens of milliseconds on the main thread, and running it at the
            // exact moment the panel starts expanding produces a visible hitch.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.detailedPolling else { return }
                self.refreshFromScript()
            }
        }
    }

    private var timer: Timer?
    private var activePlayer: PlayerApp?
    private var lastTrackKey: String = ""
    private var artworkTask: URLSessionDataTask?
    private let artworkPath = NSTemporaryDirectory() + "notchdeck-artwork.dat"
    private var tick = 0

    // MARK: - Lifecycle

    func start() {
        let center = DistributedNotificationCenter.default()
        for player in PlayerApp.allCases {
            center.addObserver(self,
                               selector: #selector(playerNotification(_:)),
                               name: NSNotification.Name(player.notificationName),
                               object: nil)
        }

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.pulse()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        checkPermission(prompting: false)
        refreshFromScript()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        DistributedNotificationCenter.default().removeObserver(self)
    }

    // MARK: - Notifications (no permission needed)

    @objc private func playerNotification(_ note: Notification) {
        let player: PlayerApp = note.name.rawValue.contains("spotify") ? .spotify : .music
        guard let info = note.userInfo else { return }

        let state = (info["Player State"] as? String ?? "").lowercased()
        guard state != "stopped" else {
            clear()
            return
        }

        guard let name = info["Name"] as? String, !name.isEmpty else { return }

        activePlayer = player
        sourceName = player.appName
        title = name
        artist = info["Artist"] as? String ?? ""
        album = info["Album"] as? String ?? ""
        isPlaying = state == "playing"

        // Music reports "Total Time" in milliseconds; Spotify uses "Duration",
        // also milliseconds.
        if let millis = (info["Total Time"] as? Int) ?? (info["Duration"] as? Int) {
            duration = Double(millis) / 1000
        }
        if let position = info["Playback Position"] as? Double {
            elapsed = position
        }

        let key = trackKey(for: player)
        if key != lastTrackKey {
            lastTrackKey = key
            elapsed = (info["Playback Position"] as? Double) ?? 0
            if permission == .granted {
                loadArtwork(for: player, urlString: info["Artwork URL"] as? String ?? "")
            } else {
                artwork = nil
            }
        }

        // A notification proves a player is alive; if we'd given up on
        // permission because nothing was running, try again.
        if permission == .noPlayerRunning { checkPermission(prompting: false) }
    }

    private func trackKey(for player: PlayerApp) -> String {
        "\(player.appName)|\(title)|\(artist)|\(album)"
    }

    private func clear() {
        guard !title.isEmpty || isPlaying || artwork != nil else { return }
        title = ""; artist = ""; album = ""
        isPlaying = false
        artwork = nil
        elapsed = 0; duration = 0
        sourceName = ""
        activePlayer = nil
        lastTrackKey = ""
    }

    // MARK: - Polling

    private func pulse() {
        tick += 1

        guard detailedPolling else {
            // Collapsed: notifications already keep the title honest, so this
            // is only here to catch a player that started before we launched.
            if tick % 30 == 0 { refreshFromScript() }
            return
        }

        // Advance the scrubber locally between script reads so it moves
        // smoothly instead of jumping once a second.
        if isPlaying, duration > 0, elapsed < duration {
            elapsed = min(elapsed + 1, duration)
        }

        // Re-read the truth every 5s, which keeps position honest after a seek
        // made elsewhere.
        if tick % 5 == 0 { refreshFromScript() }
    }

    private var runningPlayers: [PlayerApp] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        return PlayerApp.allCases.filter { running.contains($0.bundleID) }
    }

    /// Bootstrap and correct state from AppleScript. Main thread by necessity.
    func refreshFromScript() {
        let candidates = runningPlayers
        guard !candidates.isEmpty else {
            clear()
            if permission != .denied { permission = .noPlayerRunning }
            return
        }

        guard permission == .granted else {
            if permission == .noPlayerRunning || permission == .unknown {
                checkPermission(prompting: false)
            }
            return
        }

        var best: (player: PlayerApp, snapshot: Snapshot)?
        for player in candidates {
            guard let snapshot = readMetadata(from: player) else { continue }
            if snapshot.isPlaying { best = (player, snapshot); break }
            if best == nil { best = (player, snapshot) }
        }

        guard let best else {
            clear()
            return
        }
        apply(best.snapshot, from: best.player)
    }

    private func apply(_ snapshot: Snapshot, from player: PlayerApp) {
        activePlayer = player
        sourceName = player.appName
        title = snapshot.title
        artist = snapshot.artist
        album = snapshot.album
        isPlaying = snapshot.isPlaying
        elapsed = snapshot.elapsed
        duration = snapshot.duration

        let key = trackKey(for: player)
        guard key != lastTrackKey else { return }
        lastTrackKey = key
        loadArtwork(for: player, urlString: snapshot.artworkURL)
    }

    // MARK: - Permission

    /// Ask the system what our Automation status actually is, rather than
    /// inferring it from a failed script.
    func checkPermission(prompting: Bool) {
        let candidates = runningPlayers
        guard let player = candidates.first else {
            if permission != .denied { permission = .noPlayerRunning }
            return
        }

        // With `askUserIfNeeded` true this can put up a dialog, so it must not
        // run on the main thread.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let target = NSAppleEventDescriptor(bundleIdentifier: player.bundleID)
            var status: OSStatus = -1
            if let descriptor = target.aeDesc {
                status = AEDeterminePermissionToAutomateTarget(
                    descriptor,
                    AEEventClass(typeWildCard),
                    AEEventID(typeWildCard),
                    prompting
                )
            }

            let resolved: AutomationPermission
            switch status {
            case noErr: resolved = .granted
            case OSStatus(-1744): resolved = .notDetermined   // errAEEventWouldRequireUserConsent
            case OSStatus(-1743): resolved = .denied          // errAEEventNotPermitted
            case OSStatus(-600):  resolved = .noPlayerRunning // procNotFound
            default: resolved = .denied
            }

            DispatchQueue.main.async {
                guard let self else { return }
                let changed = self.permission != resolved
                self.permission = resolved
                if changed && resolved == .granted { self.refreshFromScript() }
            }
        }
    }

    func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Artwork

    private func loadArtwork(for player: PlayerApp, urlString: String) {
        artworkTask?.cancel()
        artworkTask = nil

        if player.isSpotify {
            guard let url = URL(string: urlString), !urlString.isEmpty else {
                artwork = nil
                return
            }
            let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                guard let data, let image = NSImage(data: data) else { return }
                DispatchQueue.main.async { self?.artwork = image }
            }
            artworkTask = task
            task.resume()
            return
        }

        guard permission == .granted else { artwork = nil; return }

        var error: NSDictionary?
        guard let script = NSAppleScript(source: musicArtworkScript()) else { return }
        let result = script.executeAndReturnError(&error)
        guard error == nil,
              let path = result.stringValue, path != "NOART",
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let image = NSImage(data: data)
        else {
            artwork = nil
            return
        }
        artwork = image
    }

    // MARK: - Transport

    func playPause() { command("playpause", mediaKey: MediaKey.play) }
    func nextTrack() { command("next track", mediaKey: MediaKey.next) }
    func previousTrack() { command("previous track", mediaKey: MediaKey.previous) }

    func seek(to seconds: Double) {
        guard let player = activePlayer, permission == .granted else { return }
        run("tell application \"\(player.appName)\" to set player position to \(Int(seconds))")
        elapsed = seconds
    }

    func revealPlayer() {
        guard let player = activePlayer,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID)
        else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    private func command(_ verb: String, mediaKey: Int) {
        guard let player = activePlayer, permission == .granted else {
            // Media keys drive whatever the system considers "now playing" and
            // need no Automation grant — though they do need Accessibility.
            MediaKey.post(mediaKey)
            return
        }
        run("tell application \"\(player.appName)\" to \(verb)")
        if verb == "playpause" { isPlaying.toggle() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.refreshFromScript()
        }
    }

    @discardableResult
    private func run(_ source: String) -> String? {
        assert(Thread.isMainThread, "AppleScript must run on the main thread")
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)

        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            lastScriptError = (error[NSAppleScript.errorMessage] as? String) ?? "error \(code)"
            if code == -1743 { permission = .denied }
            return nil
        }
        lastScriptError = nil
        return result?.stringValue
    }

    // MARK: - AppleScript

    private struct Snapshot {
        var title: String
        var artist: String
        var album: String
        var isPlaying: Bool
        var elapsed: Double
        var duration: Double
        var artworkURL: String
    }

    private func readMetadata(from player: PlayerApp) -> Snapshot? {
        guard let raw = run(metadataScript(for: player)) else { return nil }
        if raw == "STOPPED" || raw == "ERROR" { return nil }

        let parts = raw.components(separatedBy: "\n")
        guard parts.count >= 7 else { return nil }

        let name = parts[1].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }

        return Snapshot(
            title: name,
            artist: parts[2],
            album: parts[3],
            isPlaying: parts[0].lowercased().contains("playing"),
            elapsed: Double(parts[5]) ?? 0,
            duration: Double(parts[4]) ?? 0,
            artworkURL: parts[6]
        )
    }

    private func metadataScript(for player: PlayerApp) -> String {
        let durationExpr = player.isSpotify
            ? "((duration of current track) / 1000)"
            : "(duration of current track)"
        let artworkExpr = player.isSpotify ? "(artwork url of current track)" : "\"\""

        return """
        tell application "\(player.appName)"
            try
                set playerState to (player state as text)
                if playerState is "stopped" then return "STOPPED"
                set trackName to (name of current track) as text
                set trackArtist to (artist of current track) as text
                set trackAlbum to (album of current track) as text
                set trackDuration to (\(durationExpr)) as text
                set trackPosition to (player position) as text
                set artLink to (\(artworkExpr)) as text
                return playerState & linefeed & trackName & linefeed & trackArtist & linefeed & trackAlbum & linefeed & trackDuration & linefeed & trackPosition & linefeed & artLink
            on error
                return "ERROR"
            end try
        end tell
        """
    }

    private func musicArtworkScript() -> String {
        """
        set outPath to "\(artworkPath)"
        tell application "Music"
            try
                set artworkData to raw data of artwork 1 of current track
            on error
                return "NOART"
            end try
        end tell
        try
            set fileRef to open for access (POSIX file outPath) with write permission
            set eof fileRef to 0
            write artworkData to fileRef
            close access fileRef
        on error
            try
                close access (POSIX file outPath)
            end try
            return "NOART"
        end try
        return outPath
        """
    }
}

/// System media keys — the no-Automation fallback.
enum MediaKey {
    static let play: Int = 16
    static let next: Int = 19
    static let previous: Int = 20

    static func post(_ key: Int) {
        send(key, down: true)
        send(key, down: false)
    }

    private static func send(_ key: Int, down: Bool) {
        let flags = NSEvent.ModifierFlags(rawValue: UInt(down ? 0xA00 : 0xB00))
        let data1 = (key << 16) | (down ? 0xA00 : 0xB00)
        guard let event = NSEvent.otherEvent(with: .systemDefined,
                                             location: .zero,
                                             modifierFlags: flags,
                                             timestamp: 0,
                                             windowNumber: 0,
                                             context: nil,
                                             subtype: 8,
                                             data1: data1,
                                             data2: -1) else { return }
        event.cgEvent?.post(tap: .cghidEventTap)
    }
}
