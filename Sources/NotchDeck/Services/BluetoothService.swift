import AppKit
import Combine

/// Battery levels for connected Bluetooth accessories — AirPods (per bud plus
/// the case), Magic Mouse, Magic Keyboard, trackpads, controllers.
///
/// There is no public API for this, and the IORegistry only covers HID-class
/// accessories. `system_profiler SPBluetoothDataType -json` covers everything
/// macOS itself knows about, so we shell out to it on a slow timer.
final class BluetoothService: ObservableObject {

    struct Reading: Identifiable, Hashable {
        let label: String       // "", "L", "R", "Case"
        let percent: Int
        var id: String { label + String(percent) }
    }

    struct Device: Identifiable, Hashable {
        let id: String
        let name: String
        let kind: Kind
        let readings: [Reading]

        /// Worst level across all cells — what a low-battery warning keys off.
        var lowestPercent: Int { readings.map(\.percent).min() ?? 100 }

        enum Kind: String {
            case headphones, mouse, keyboard, trackpad, controller, other

            var symbol: String {
                switch self {
                case .headphones: return "airpods"
                case .mouse: return "magicmouse"
                case .keyboard: return "keyboard"
                case .trackpad: return "rectangle.and.hand.point.up.left"
                case .controller: return "gamecontroller"
                case .other: return "dot.radiowaves.left.and.right"
                }
            }

            static func from(_ minorType: String?, name: String) -> Kind {
                let haystack = ((minorType ?? "") + " " + name).lowercased()
                if haystack.contains("headphone") || haystack.contains("airpod")
                    || haystack.contains("headset") || haystack.contains("beats") { return .headphones }
                if haystack.contains("mouse") { return .mouse }
                if haystack.contains("keyboard") { return .keyboard }
                if haystack.contains("trackpad") { return .trackpad }
                if haystack.contains("gamepad") || haystack.contains("controller") { return .controller }
                return .other
            }
        }
    }

    @Published private(set) var devices: [Device] = []
    @Published private(set) var lastUpdated: Date?

    /// Called once per device each time it newly drops under the threshold.
    var onLowBattery: ((Device) -> Void)?

    private let lowThreshold = 20
    private var warned = Set<String>()
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private let queue = DispatchQueue(label: "com.shaan.notchdeck.bluetooth", qos: .utility)

    // MARK: - Lifecycle

    func start() {
        // Toggling the preference calls this again; don't stack timers.
        guard timer == nil else { return }

        refresh()

        // Ten minutes. `system_profiler` spawns a process that burns a second or
        // more of CPU, and accessory batteries do not move fast. Wake and the
        // menu bar's Refresh Devices cover the impatient cases.
        let timer = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Give Bluetooth a moment to reconnect after a lid open.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    // MARK: - Refresh

    func refresh() {
        queue.async { [weak self] in
            guard let self, let data = Self.runSystemProfiler() else { return }
            let parsed = Self.parse(data)
            DispatchQueue.main.async {
                self.apply(parsed)
            }
        }
    }

    private func apply(_ parsed: [Device]) {
        devices = parsed
        lastUpdated = Date()

        let currentlyLow = Set(parsed.filter { $0.lowestPercent <= lowThreshold }.map(\.id))

        for device in parsed where device.lowestPercent <= lowThreshold && !warned.contains(device.id) {
            onLowBattery?(device)
        }
        // Reset the warning once a device is charged again, so it can warn next time.
        warned = currentlyLow
    }

    // MARK: - system_profiler

    private static func runSystemProfiler() -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPBluetoothDataType", "-json", "-detailLevel", "basic"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        do { try process.run() } catch { return nil }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data.isEmpty ? nil : data
    }

    private static func parse(_ data: Data) -> [Device] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]]
        else { return [] }

        var results: [Device] = []

        for section in sections {
            guard let connected = section["device_connected"] as? [[String: Any]] else { continue }

            for entry in connected {
                for (name, raw) in entry {
                    guard let properties = raw as? [String: Any] else { continue }
                    let readings = self.readings(from: properties)
                    guard !readings.isEmpty else { continue }

                    let minorType = properties["device_minorType"] as? String
                    results.append(Device(
                        id: (properties["device_address"] as? String) ?? name,
                        name: name,
                        kind: Device.Kind.from(minorType, name: name),
                        readings: readings
                    ))
                }
            }
        }

        return results.sorted { $0.name < $1.name }
    }

    /// Levels arrive as strings like "80%". AirPods report Left/Right/Case
    /// separately; most other accessories report a single "Main".
    private static func readings(from properties: [String: Any]) -> [Reading] {
        let mapping: [(key: String, label: String)] = [
            ("device_batteryLevelMain", ""),
            ("device_batteryLevel", ""),
            ("device_batteryLevelLeft", "L"),
            ("device_batteryLevelRight", "R"),
            ("device_batteryLevelCase", "Case")
        ]

        var found: [Reading] = []
        for (key, label) in mapping {
            guard let raw = properties[key] else { continue }
            guard let percent = percentValue(raw) else { continue }
            // Don't list the same unlabelled level twice.
            if label.isEmpty && found.contains(where: { $0.label.isEmpty }) { continue }
            found.append(Reading(label: label, percent: percent))
        }
        return found
    }

    private static func percentValue(_ raw: Any) -> Int? {
        if let number = raw as? Int { return clamp(number) }
        if let number = raw as? Double { return clamp(Int(number)) }
        if let text = raw as? String {
            let digits = text.replacingOccurrences(of: "%", with: "")
                .trimmingCharacters(in: .whitespaces)
            if let value = Int(digits) { return clamp(value) }
        }
        return nil
    }

    private static func clamp(_ value: Int) -> Int? {
        guard value >= 0, value <= 100 else { return nil }
        return value
    }
}
