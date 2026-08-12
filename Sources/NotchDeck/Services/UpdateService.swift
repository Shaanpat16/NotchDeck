import AppKit
import Combine

/// Checks GitHub Releases for a newer version.
///
/// Two deliberate limits, because this is the app's only unsolicited network
/// request and that deserves restraint:
///
///   * It checks once a day at most, and only on launch — not on a timer.
///   * It never downloads or installs anything. It tells you a version exists
///     and opens the release page. Silent self-updating is a large amount of
///     trust to ask for in exchange for saving one click.
///
/// It can also be switched off entirely, in which case no request is ever made.
final class UpdateService: ObservableObject {

    struct Release: Equatable {
        let version: String
        let url: URL
        let notes: String
    }

    @Published private(set) var available: Release?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var isChecking = false

    /// The repository to ask about, read from Info.plist so a fork doesn't have
    /// to edit Swift to point somewhere else.
    private var repository: String {
        Bundle.main.object(forInfoDictionaryKey: "NDUpdateRepository") as? String
            ?? "Shaanpat16/NotchDeck"
    }

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    private let defaults = UserDefaults.standard
    private let lastCheckKey = "lastUpdateCheck"
    private let minimumInterval: TimeInterval = 60 * 60 * 24

    private var task: URLSessionDataTask?

    init() {
        if let stored = defaults.object(forKey: lastCheckKey) as? Date {
            lastChecked = stored
        }
    }

    deinit { task?.cancel() }

    // MARK: - Checking

    /// Called on launch. Does nothing if the setting is off or we looked
    /// recently, so it's safe to call unconditionally.
    func checkIfDue() {
        guard Preferences.shared.checkForUpdates else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < minimumInterval { return }
        check()
    }

    /// Called when you press the button, which should always actually check.
    func check(completion: ((Bool) -> Void)? = nil) {
        guard !isChecking else { return }
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else {
            completion?(false)
            return
        }

        isChecking = true

        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("NotchDeck/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        task?.cancel()
        task = URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isChecking = false
                self.lastChecked = Date()
                self.defaults.set(self.lastChecked, forKey: self.lastCheckKey)

                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let tag = json["tag_name"] as? String,
                      let link = json["html_url"] as? String,
                      let releaseURL = URL(string: link)
                else {
                    // No release yet, rate limited, or offline. None of those are
                    // worth interrupting anyone about.
                    completion?(false)
                    return
                }

                // Drafts and prereleases are for the author, not for everyone.
                if (json["draft"] as? Bool) == true || (json["prerelease"] as? Bool) == true {
                    completion?(false)
                    return
                }

                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                guard Self.isNewer(latest, than: self.currentVersion) else {
                    self.available = nil
                    completion?(false)
                    return
                }

                self.available = Release(version: latest,
                                         url: releaseURL,
                                         notes: (json["body"] as? String) ?? "")
                completion?(true)
            }
        }
        task?.resume()
    }

    func openReleasePage() {
        guard let release = available else {
            if let url = URL(string: "https://github.com/\(repository)/releases/latest") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        NSWorkspace.shared.open(release.url)
    }

    func dismiss() { available = nil }

    // MARK: - Comparison

    /// Numeric component comparison rather than string comparison, which would
    /// put 1.10.0 behind 1.9.0. Missing components count as zero, so "1.2"
    /// and "1.2.0" are correctly equal.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = components(candidate)
        let b = components(current)
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version
            .split(separator: ".")
            .map { part in Int(part.prefix { $0.isNumber }) ?? 0 }
    }
}
