import Foundation
import IOKit.ps
import Combine

/// Battery level, charge state and time estimates via IOKit power sources.
/// No entitlements or permissions required.
final class BatteryService: ObservableObject {

    @Published private(set) var percent: Int = 100
    @Published private(set) var pluggedIn: Bool = false
    @Published private(set) var isCharging: Bool = false
    @Published private(set) var hasBattery: Bool = true
    /// Minutes remaining; nil while the system is still calculating.
    @Published private(set) var minutesRemaining: Int?

    private var timer: Timer?
    private var runLoopSource: CFRunLoopSource?

    func start() {
        sample()

        // Power-source changes push an immediate update…
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let service = Unmanaged<BatteryService>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { service.sample() }
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            runLoopSource = source
        }

        // …and a slow poll keeps the percentage honest.
        let timer = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
            self.runLoopSource = nil
        }
    }

    var statusText: String {
        if !hasBattery { return "AC Power" }
        if isCharging {
            if let minutes = minutesRemaining, minutes > 0 {
                return "\(formatted(minutes)) to full"
            }
            return "Charging"
        }
        if pluggedIn { return percent >= 100 ? "Charged" : "Plugged in" }
        if let minutes = minutesRemaining, minutes > 0 {
            return "\(formatted(minutes)) left"
        }
        return "On battery"
    }

    private func formatted(_ minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        return hours > 0 ? "\(hours)h \(mins)m" : "\(mins)m"
    }

    private func sample() {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            hasBattery = false
            return
        }

        var found = false

        for source in list {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?
                .takeUnretainedValue() as? [String: Any] else { continue }

            guard let type = description[kIOPSTypeKey] as? String,
                  type == kIOPSInternalBatteryType else { continue }

            found = true

            let current = description[kIOPSCurrentCapacityKey] as? Int ?? 0
            let maximum = description[kIOPSMaxCapacityKey] as? Int ?? 100
            let level = maximum > 0 ? Int((Double(current) / Double(maximum) * 100).rounded()) : 0

            let state = description[kIOPSPowerSourceStateKey] as? String ?? kIOPSBatteryPowerValue
            let onAC = state == kIOPSACPowerValue
            let charging = description[kIOPSIsChargingKey] as? Bool ?? false

            let toFull = description[kIOPSTimeToFullChargeKey] as? Int ?? -1
            let toEmpty = description[kIOPSTimeToEmptyKey] as? Int ?? -1
            let remaining = charging ? toFull : toEmpty

            if percent != level { percent = level }
            if pluggedIn != onAC { pluggedIn = onAC }
            if isCharging != charging { isCharging = charging }
            let newRemaining = remaining > 0 ? remaining : nil
            if minutesRemaining != newRemaining { minutesRemaining = newRemaining }
            break
        }

        if hasBattery != found { hasBattery = found }
        if !found {
            // Desktop Mac — treat as permanently on wall power.
            if !pluggedIn { pluggedIn = true }
            if percent != 100 { percent = 100 }
        }
    }
}
