import AppKit
import Combine

/// Whether a Focus / Do Not Disturb is currently on.
///
/// There is no public API for this. macOS keeps the answer in a JSON file under
/// `~/Library/DoNotDisturb/DB/`, which is readable on most setups — but not all,
/// so everything here fails soft: if we can't tell, we report "not active" and
/// mark ourselves unavailable rather than guessing.
final class FocusService: ObservableObject {

    @Published private(set) var isActive: Bool = false
    @Published private(set) var modeName: String?
    @Published private(set) var available: Bool = false

    private var timer: Timer?

    private var assertionsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/Assertions.json")
    }

    private var configurationsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/DoNotDisturb/DB/ModeConfigurations.json")
    }

    // MARK: - Lifecycle

    func start() {
        guard timer == nil else { return }
        sample()

        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.sample()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Should transient HUDs stay quiet right now?
    var shouldSuppressInterruptions: Bool {
        Preferences.shared.respectFocus && available && isActive
    }

    // MARK: - Reading

    private func sample() {
        guard let data = try? Data(contentsOf: assertionsURL) else {
            if available { available = false }
            if isActive { isActive = false }
            return
        }

        if !available { available = true }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = root["data"] as? [[String: Any]]
        else {
            if isActive { isActive = false }
            return
        }

        var identifier: String?
        for record in records {
            guard let assertions = record["storeAssertionRecords"] as? [[String: Any]],
                  !assertions.isEmpty else { continue }

            for assertion in assertions {
                if let details = assertion["assertionDetails"] as? [String: Any],
                   let mode = details["assertionDetailsModeIdentifier"] as? String {
                    identifier = mode
                    break
                }
            }
            if identifier == nil { identifier = "" }  // active but unnamed
            break
        }

        let active = identifier != nil
        if isActive != active { isActive = active }

        let name = identifier.flatMap { displayName(for: $0) }
        if modeName != name { modeName = name }
    }

    /// Turn `com.apple.donotdisturb.mode.work` into whatever the user named it.
    private func displayName(for identifier: String) -> String? {
        guard !identifier.isEmpty else { return nil }

        if let data = try? Data(contentsOf: configurationsURL),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modes = root["data"] as? [[String: Any]] {
            for entry in modes {
                guard let configurations = entry["modeConfigurations"] as? [String: Any],
                      let match = configurations[identifier] as? [String: Any],
                      let mode = match["mode"] as? [String: Any],
                      let name = mode["name"] as? String
                else { continue }
                return name
            }
        }

        // Fall back to the tail of the identifier, title-cased.
        let tail = identifier.components(separatedBy: ".").last ?? identifier
        return tail.prefix(1).uppercased() + tail.dropFirst()
    }
}
