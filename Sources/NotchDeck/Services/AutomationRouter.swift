import AppKit

/// Lets Shortcuts, Siri (via Shortcuts), scripts and other apps drive NotchDeck
/// through `notchdeck://` URLs.
///
/// ## Why a URL scheme and not App Intents
///
/// App Intents is the modern answer, and it's what macOS 27's Siri AI reaches
/// for. But intents are only discoverable if the build runs Xcode's
/// `appintentsmetadataprocessor`, which generates the `Metadata.appintents`
/// bundle that Shortcuts reads. SwiftPM does not run it, so an App Intents
/// implementation here would compile, ship, and then silently never appear in
/// Shortcuts — worse than not having one.
///
/// A URL scheme needs nothing but `CFBundleURLTypes`, works from Shortcuts'
/// "Open URLs" action today, and is callable from `open "notchdeck://…"` in any
/// script. If this ever moves to a real Xcode project, add App Intents on top;
/// the routing below is already the right shape for it.
///
/// ```
/// open "notchdeck://open?tab=clipboard"
/// open "notchdeck://clipboard/copy?index=2"
/// open "notchdeck://ask?prompt=summarise%20my%20clipboard"
/// open "notchdeck://keepawake?on=toggle"
/// ```
enum AutomationRouter {

    static let scheme = "notchdeck"

    @discardableResult
    static func handle(_ url: URL, state: NotchState) -> Bool {
        guard url.scheme?.lowercased() == scheme else { return false }

        // notchdeck://clipboard/copy  →  host "clipboard", path "/copy"
        let host = (url.host ?? "").lowercased()
        let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let query = parameters(from: url)

        switch (host, path) {

        case ("toggle", _):
            state.toggle()

        case ("close", _):
            state.close()

        case ("open", _):
            if let name = query["tab"], let tab = NotchTab(rawValue: name) {
                state.open(tab: tab)
            } else {
                state.open(tab: state.tab)
            }

        case ("shelf", "add"):
            let paths = query["path"].map { [$0] } ?? []
            let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            state.accept(urls: urls.filter { FileManager.default.fileExists(atPath: $0.path) })

        case ("shelf", "clear"):
            state.shelf.clear()

        case ("clipboard", "copy"):
            let index = Int(query["index"] ?? "0") ?? 0
            let entries = state.clipboard.filtered
            guard index >= 0, index < entries.count else { return true }
            state.clipboard.copy(entries[index])

        case ("clipboard", "search"), ("clipboard", ""):
            state.clipboard.query = query["q"] ?? ""
            state.open(tab: .clipboard)

        case ("ask", _):
            guard let prompt = query["prompt"], !prompt.isEmpty else {
                state.open(tab: .claude)
                return true
            }
            state.open(tab: .claude)
            // Give the pane a beat to appear before the answer starts landing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                state.claude.send(prompt)
            }

        case ("keepawake", _):
            let requested = (query["on"] ?? "toggle").lowercased()
            let currentlyOn = state.systemActions.keepingAwake
            let shouldBeOn: Bool
            switch requested {
            case "1", "true", "yes", "on": shouldBeOn = true
            case "0", "false", "no", "off": shouldBeOn = false
            default: shouldBeOn = !currentlyOn
            }
            if shouldBeOn != currentlyOn { state.systemActions.toggleKeepAwake() }

        case ("darkmode", _):
            state.systemActions.toggleDarkMode()

        case ("hideothers", _):
            state.systemActions.hideAllOtherApps()

        case ("emptytrash", _):
            state.systemActions.emptyTrash()

        case ("quitall", _):
            // Deliberately does *not* quit anything. A URL is far too easy to
            // fire by accident for something this destructive, so it just opens
            // the Desk tab where the two-step confirmation lives.
            state.open(tab: .desk)
            state.systemActions.refreshApps()

        default:
            return false
        }

        return true
    }

    private static func parameters(from url: URL) -> [String: String] {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return [:] }

        var result: [String: String] = [:]
        for item in items where item.value != nil {
            result[item.name.lowercased()] = item.value
        }
        return result
    }
}
