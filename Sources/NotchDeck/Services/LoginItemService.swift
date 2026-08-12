import AppKit
import ServiceManagement
import Combine

/// Start NotchDeck when you log in.
///
/// `SMAppService` needs the app to live in a stable location — running it out
/// of `dist/` will register a path that disappears on the next build, so this
/// reports where it registered from.
final class LoginItemService: ObservableObject {

    @Published private(set) var enabled: Bool = false
    @Published private(set) var lastError: String?

    init() {
        refresh()
    }

    func refresh() {
        enabled = SMAppService.mainApp.status == .enabled
    }

    var isInApplicationsFolder: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    func set(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        refresh()
    }

    func toggle() {
        set(!enabled)
    }
}
