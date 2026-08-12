import AppKit
import Combine
import IOKit.pwr_mgt

/// One-tap versions of things macOS makes you dig for.
///
/// Nothing here is destructive without a confirmation in the UI, and nothing
/// asks for sudo — anything that would (flushing DNS, for instance) is
/// deliberately left out rather than shipped as a password prompt.
final class SystemActionsService: ObservableObject {

    @Published private(set) var status: String?
    @Published private(set) var keepingAwake: Bool = false
    @Published private(set) var hiddenFilesShown: Bool = false
    @Published private(set) var quittableApps: [NSRunningApplication] = []

    private var sleepAssertion: IOPMAssertionID = 0

    /// Apps that shouldn't be swept up by "quit everything".
    private let protectedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.systempreferences",
        "com.shaan.notchdeck"
    ]

    init() {
        hiddenFilesShown = UserDefaults(suiteName: "com.apple.finder")?
            .bool(forKey: "AppleShowAllFiles") ?? false
        refreshApps()
    }

    // MARK: - Running apps

    func refreshApps() {
        let ours = Bundle.main.bundleIdentifier
        quittableApps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .filter { app in
                guard let id = app.bundleIdentifier else { return false }
                return !protectedBundleIDs.contains(id) && id != ours
            }
            .sorted { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
    }

    /// Asks each app to quit. `terminate()` is the polite request — apps with
    /// unsaved work will put up their own save dialog rather than lose it.
    @discardableResult
    func quitAllApps(force: Bool = false) -> Int {
        refreshApps()
        let targets = quittableApps
        for app in targets {
            if force { app.forceTerminate() } else { app.terminate() }
        }
        report("Asked \(targets.count) app\(targets.count == 1 ? "" : "s") to quit")

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.refreshApps()
        }
        return targets.count
    }

    func quit(_ app: NSRunningApplication) {
        app.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.refreshApps()
        }
    }

    func hideAllOtherApps() {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .forEach { $0.hide() }
        report("Hid every other app")
    }

    // MARK: - Keep awake

    func toggleKeepAwake() {
        if keepingAwake {
            IOPMAssertionRelease(sleepAssertion)
            sleepAssertion = 0
            keepingAwake = false
            report("Sleep back to normal")
            return
        }

        var assertion: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "NotchDeck keep awake" as CFString,
            &assertion
        )

        guard result == kIOReturnSuccess else {
            report("Couldn't hold the display awake")
            return
        }
        sleepAssertion = assertion
        keepingAwake = true
        report("Display will stay awake")
    }

    // MARK: - Finder / system

    func toggleHiddenFiles() {
        let next = !hiddenFilesShown
        shell("/usr/bin/defaults",
              ["write", "com.apple.finder", "AppleShowAllFiles", "-bool", next ? "YES" : "NO"])
        shell("/usr/bin/killall", ["Finder"])
        hiddenFilesShown = next
        report(next ? "Hidden files visible" : "Hidden files hidden")
    }

    func restartFinder() {
        shell("/usr/bin/killall", ["Finder"])
        report("Finder restarted")
    }

    func restartDock() {
        shell("/usr/bin/killall", ["Dock"])
        report("Dock restarted")
    }

    func sleepDisplay() {
        shell("/usr/bin/pmset", ["displaysleepnow"])
        report("Display asleep")
    }

    func lockScreen() {
        let path = "/System/Library/CoreServices/Menu Extras/User.menu/Contents/Resources/CGSession"
        if FileManager.default.isExecutableFile(atPath: path) {
            shell(path, ["-suspend"])
        } else {
            shell("/usr/bin/pmset", ["displaysleepnow"])
        }
        report("Locked")
    }

    func emptyTrash() {
        runScript("tell application \"Finder\" to empty trash")
        report("Trash emptied")
    }

    func ejectAllDisks() {
        runScript("tell application \"Finder\" to eject (every disk whose ejectable is true)")
        report("Ejected removable disks")
    }

    func toggleDarkMode() {
        runScript("""
        tell application "System Events"
            tell appearance preferences
                set dark mode to not dark mode
            end tell
        end tell
        """)
        report("Appearance switched")
    }

    // MARK: - Plumbing

    private func report(_ message: String) {
        status = message
        let snapshot = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.status == snapshot { self?.status = nil }
        }
    }

    private func shell(_ path: String, _ arguments: [String]) {
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
            process.waitUntilExit()
        }
    }

    /// AppleScript on the main thread — see the note in `MediaService`.
    private func runScript(_ source: String) {
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            let message = (error[NSAppleScript.errorMessage] as? String) ?? "script failed"
            report(message)
        }
    }
}
