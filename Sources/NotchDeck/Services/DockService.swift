import AppKit
import ApplicationServices
import Combine

/// Where the Dock is and what's in it.
///
/// The Dock has no plugin API and can't be modified, so anything that decorates
/// it has to work from the outside: ask the Accessibility API for the position
/// of every icon, then draw your own windows over those coordinates. That's how
/// every Dock utility on the Mac works, and it's what the preview popup and the
/// split deck are built on.
///
/// Needs Accessibility permission. Without it `items` stays empty and the
/// features that depend on it simply don't appear.
final class DockService: ObservableObject {

    enum Edge: String {
        case bottom, left, right

        var isHorizontal: Bool { self == .bottom }
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        /// Screen coordinates, Cocoa orientation (origin bottom-left).
        let frame: CGRect
        /// The app bundle, from the item's `AXURL`. Far more reliable than the
        /// title for finding the running app — titles get localised, truncated
        /// and duplicated.
        let url: URL?
        let subrole: String

        /// Whether AX *claims* the app is running. Advisory only: the attribute
        /// is missing on some items, so nothing gates on it.
        let axRunning: Bool?

        var isApplication: Bool {
            // Empty subrole is treated as "probably an app" rather than
            // excluded — being strict here silently killed the previews.
            subrole == "AXApplicationDockItem" || subrole.isEmpty
        }

        var runningApp: NSRunningApplication? {
            DockService.resolve(url: url, title: title)
        }

        var processIdentifier: pid_t? { runningApp?.processIdentifier }
        var bundleIdentifier: String? { runningApp?.bundleIdentifier }
    }

    @Published private(set) var items: [Item] = []
    @Published private(set) var dockFrame: CGRect = .zero
    @Published private(set) var edge: Edge = .bottom
    @Published private(set) var trusted: Bool = false

    private var timer: Timer?

    // MARK: - Permission

    /// Prompts the first time; afterwards it's a plain status check.
    @discardableResult
    func refreshTrust(prompting: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompting]
        let result = AXIsProcessTrustedWithOptions(options as CFDictionary)
        if trusted != result { trusted = result }
        return result
    }

    /// Where the *running* app actually lives.
    ///
    /// Worth showing: an Accessibility entry granted to a copy in `dist/` does
    /// nothing for a copy running from `/Applications`, and Settings shows both
    /// as "NotchDeck".
    var bundlePath: String { Bundle.main.bundlePath }

    /// Accessibility is frequently only re-evaluated for a process at launch.
    /// If the grant is there but `AXIsProcessTrusted` still says no, relaunching
    /// is the fix — so offer it rather than making you find Quit and reopen.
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

    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Lifecycle

    func start() {
        guard timer == nil else { return }
        refreshTrust()
        refresh()

        // 2 Hz. Icon positions only move when you open or quit something, but
        // the AX round-trip is cheap enough that watching for it beats wiring
        // up notifications on a process we don't own.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Reading

    func refresh() {
        guard refreshTrust() else {
            if !items.isEmpty { items = [] }
            return
        }

        readEdge()

        guard let dock = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.apple.dock").first else { return }

        let application = AXUIElementCreateApplication(dock.processIdentifier)
        guard let list = firstList(in: application) else { return }
        guard let elements = children(of: list) else { return }

        var found: [Item] = []
        var bounds = CGRect.null

        for element in elements {
            guard let title = string(element, kAXTitleAttribute), !title.isEmpty else { continue }
            guard let position = point(element, kAXPositionAttribute),
                  let size = size(element, kAXSizeAttribute) else { continue }

            let subrole = string(element, kAXSubroleAttribute) ?? ""
            guard subrole != "AXSeparatorDockItem" else { continue }

            let rect = flipped(CGRect(origin: position, size: size))
            bounds = bounds.isNull ? rect : bounds.union(rect)

            found.append(Item(id: "\(title)-\(Int(rect.minX))",
                              title: title,
                              frame: rect,
                              url: url(element, kAXURLAttribute),
                              subrole: subrole,
                              axRunning: bool(element, "AXIsApplicationRunning")))
        }

        if items != found { items = found }
        let frame = bounds.isNull ? .zero : bounds
        if dockFrame != frame { dockFrame = frame }
    }

    private func readEdge() {
        let raw = UserDefaults(suiteName: "com.apple.dock")?.string(forKey: "orientation") ?? "bottom"
        let resolved = Edge(rawValue: raw) ?? .bottom
        if edge != resolved { edge = resolved }
    }

    // MARK: - AX helpers

    private func children(of element: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return nil }
        return value as? [AXUIElement]
    }

    /// The Dock's icons live in a single `AXList` child of the application.
    private func firstList(in application: AXUIElement) -> AXUIElement? {
        guard let top = children(of: application) else { return nil }
        for child in top where string(child, kAXRoleAttribute) == kAXListRole as String {
            return child
        }
        // Some layouts nest it one deeper.
        for child in top {
            guard let nested = children(of: child) else { continue }
            for candidate in nested where string(candidate, kAXRoleAttribute) == kAXListRole as String {
                return candidate
            }
        }
        return nil
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    private func url(_ element: AXUIElement, _ attribute: String) -> URL? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? URL
    }

    private func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? Bool
    }

    private func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let raw = value else { return nil }
        var result = CGPoint.zero
        guard AXValueGetValue(raw as! AXValue, .cgPoint, &result) else { return nil }
        return result
    }

    private func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let raw = value else { return nil }
        var result = CGSize.zero
        guard AXValueGetValue(raw as! AXValue, .cgSize, &result) else { return nil }
        return result
    }

    /// Accessibility reports y downward from the top of the primary display;
    /// `NSEvent.mouseLocation` and window frames are y-up. Everything in this
    /// app uses the Cocoa convention, so convert once here.
    private func flipped(_ rect: CGRect) -> CGRect {
        guard let primary = NSScreen.screens.first else { return rect }
        let height = primary.frame.maxY
        return CGRect(x: rect.origin.x,
                      y: height - rect.origin.y - rect.height,
                      width: rect.width,
                      height: rect.height)
    }

    // MARK: - Lookup

    func item(at location: CGPoint) -> Item? {
        items.first { $0.frame.contains(location) }
    }

    /// Bundle URL first, localized name as a fallback.
    fileprivate static func resolve(url: URL?, title: String) -> NSRunningApplication? {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }

        if let url {
            let target = url.standardizedFileURL
            if let match = running.first(where: { $0.bundleURL?.standardizedFileURL == target }) {
                return match
            }
        }
        return running.first { $0.localizedName == title }
    }

    // MARK: - Diagnostics

    /// What the preview logic sees right now, for the readout in Desk → Dock.
    func describe(at location: CGPoint) -> String {
        guard trusted else { return "no Accessibility permission" }
        guard !items.isEmpty else { return "permission granted, 0 Dock icons read" }
        guard let item = item(at: location) else {
            return "\(items.count) icons · pointer not over one"
        }

        guard let app = item.runningApp else {
            return "\(item.title) · not running (subrole \(item.subrole.isEmpty ? "none" : item.subrole))"
        }
        return "\(item.title) · pid \(app.processIdentifier) · reachable"
    }
}
