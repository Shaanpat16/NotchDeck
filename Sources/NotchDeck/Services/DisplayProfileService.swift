import AppKit
import CoreGraphics
import Combine

/// Save a monitor setup and put it back later.
///
/// macOS remembers *a* arrangement per display set, but it loses resolutions
/// often enough to be annoying, and it has no concept of "I want this layout at
/// the desk and that one at home with the same monitors". Profiles are keyed by
/// which displays are attached, so the ones for your desk only appear at your
/// desk.
final class DisplayProfileService: ObservableObject {

    struct DisplaySetting: Codable, Equatable {
        var vendor: UInt32
        var model: UInt32
        var serial: UInt32
        var width: Int
        var height: Int
        var refreshRate: Double
        var originX: Int
        var originY: Int
        var isMain: Bool

        /// Stable across unplugs; `CGDirectDisplayID` is not.
        var fingerprint: String { "\(vendor)-\(model)-\(serial)" }
    }

    struct Profile: Codable, Identifiable, Equatable {
        var id: UUID = UUID()
        var name: String
        var displays: [DisplaySetting]
        var createdAt: Date = Date()

        /// The set of screens this profile was captured on.
        var signature: String {
            displays.map(\.fingerprint).sorted().joined(separator: "|")
        }
    }

    @Published private(set) var profiles: [Profile] = []
    @Published private(set) var status: String?
    @Published private(set) var attachedSignature: String = ""

    /// Only the profiles that match the monitors currently plugged in.
    var applicable: [Profile] {
        profiles.filter { $0.signature == attachedSignature }
    }

    var others: [Profile] {
        profiles.filter { $0.signature != attachedSignature }
    }

    private let storeKey = "displayProfiles"
    private var observer: NSObjectProtocol?

    init() {
        load()
        refreshAttached()
    }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAttached()
        }
    }

    func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
    }

    func refreshAttached() {
        attachedSignature = Profile(name: "", displays: currentSettings()).signature
    }

    // MARK: - Capture

    func currentSettings() -> [DisplaySetting] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }

        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }

        return ids.compactMap { id in
            let bounds = CGDisplayBounds(id)
            let mode = CGDisplayCopyDisplayMode(id)
            return DisplaySetting(vendor: CGDisplayVendorNumber(id),
                                  model: CGDisplayModelNumber(id),
                                  serial: CGDisplaySerialNumber(id),
                                  width: mode?.width ?? Int(bounds.width),
                                  height: mode?.height ?? Int(bounds.height),
                                  refreshRate: mode?.refreshRate ?? 0,
                                  originX: Int(bounds.origin.x),
                                  originY: Int(bounds.origin.y),
                                  isMain: CGDisplayIsMain(id) != 0)
        }
    }

    func save(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let settings = currentSettings()
        guard !settings.isEmpty else {
            report("No displays found")
            return
        }

        let profile = Profile(name: trimmed.isEmpty ? defaultName(for: settings) : trimmed,
                              displays: settings)
        profiles.append(profile)
        persist()
        refreshAttached()
        report("Saved \(profile.name)")
    }

    func delete(_ profile: Profile) {
        profiles.removeAll { $0.id == profile.id }
        persist()
    }

    private func defaultName(for settings: [DisplaySetting]) -> String {
        settings.count == 1 ? "Laptop only" : "\(settings.count) displays"
    }

    // MARK: - Apply

    func apply(_ profile: Profile) {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else {
            report("No displays found")
            return
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return }

        // Match saved entries to live displays by fingerprint, not by index —
        // display IDs shuffle between reboots.
        var pairs: [(CGDirectDisplayID, DisplaySetting)] = []
        for id in ids {
            let fingerprint = "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
            guard let setting = profile.displays.first(where: { $0.fingerprint == fingerprint }) else { continue }
            pairs.append((id, setting))
        }

        guard !pairs.isEmpty else {
            report("Those displays aren't connected")
            return
        }

        var configuration: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configuration) == .success, let configuration else {
            report("Couldn't start a display change")
            return
        }

        for (id, setting) in pairs {
            if let mode = bestMode(for: id, setting: setting) {
                CGConfigureDisplayWithDisplayMode(configuration, id, mode, nil)
            }
            CGConfigureDisplayOrigin(configuration,
                                     id,
                                     Int32(setting.originX),
                                     Int32(setting.originY))
        }

        // `.permanently` so it survives a reboot, matching what the user did by
        // hand in System Settings.
        let result = CGCompleteDisplayConfiguration(configuration, .permanently)
        if result == .success {
            report("Applied \(profile.name)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.refreshAttached()
            }
        } else {
            report("Display change refused (\(result.rawValue))")
        }
    }

    /// Exact match on size first, then the closest refresh rate at that size.
    private func bestMode(for id: CGDirectDisplayID, setting: DisplaySetting) -> CGDisplayMode? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any] as CFDictionary
        guard let modes = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else {
            return nil
        }

        let sameSize = modes.filter { $0.width == setting.width && $0.height == setting.height }
        guard !sameSize.isEmpty else { return nil }

        return sameSize.min { lhs, rhs in
            abs(lhs.refreshRate - setting.refreshRate) < abs(rhs.refreshRate - setting.refreshRate)
        }
    }

    // MARK: - Persistence

    private func persist() {
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let decoded = try? JSONDecoder().decode([Profile].self, from: data) else { return }
        profiles = decoded
    }

    private func report(_ message: String) {
        status = message
        let snapshot = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.status == snapshot { self?.status = nil }
        }
    }
}
