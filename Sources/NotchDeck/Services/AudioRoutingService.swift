import AppKit
import CoreAudio
import Combine

/// macOS switches output to your AirPods and then forgets everything else —
/// most notably that laptop speakers and headphones want completely different
/// volumes. This remembers a level per device and restores it on switch.
final class AudioRoutingService: ObservableObject {

    @Published private(set) var deviceName: String = ""
    @Published private(set) var deviceUID: String = ""
    @Published private(set) var volume: Float = 0.5

    /// (device name, restored volume, whether a remembered level was applied)
    var onDeviceChanged: ((String, Float, Bool) -> Void)?

    private var timer: Timer?
    private var currentDevice: AudioDeviceID?
    private var primed = false
    private let defaultsKey = "audioVolumeByDevice"

    // MARK: - Lifecycle

    func start() {
        guard timer == nil else { return }
        sample()
        primed = true

        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        rememberCurrentVolume()
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Sampling

    private func sample() {
        guard let device = AudioIO.defaultOutputDevice() else { return }

        if device == currentDevice {
            // Same device — just keep the remembered level current.
            if let level = AudioIO.volume(of: device) {
                if abs(level - volume) > 0.001 { volume = level }
                store(level, for: deviceUID)
            }
            return
        }

        // Device changed. Save the old one's level before moving on.
        rememberCurrentVolume()

        let uid = AudioIO.uid(of: device) ?? "device-\(device)"
        let name = AudioIO.name(of: device) ?? "Output"
        currentDevice = device
        deviceUID = uid
        deviceName = name

        var restored = false
        var level = AudioIO.volume(of: device) ?? 0.5

        if Preferences.shared.rememberVolumePerDevice,
           let remembered = storedVolume(for: uid),
           abs(remembered - level) > 0.02,
           AudioIO.setVolume(remembered, on: device) {
            level = remembered
            restored = true
        }

        volume = level

        if primed {
            onDeviceChanged?(name, level, restored)
        }
    }

    private func rememberCurrentVolume() {
        guard let device = currentDevice, !deviceUID.isEmpty,
              let level = AudioIO.volume(of: device) else { return }
        store(level, for: deviceUID)
    }

    // MARK: - Persistence

    private func store(_ level: Float, for uid: String) {
        guard !uid.isEmpty else { return }
        var map = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        map[uid] = Double(level)
        UserDefaults.standard.set(map, forKey: defaultsKey)
    }

    private func storedVolume(for uid: String) -> Float? {
        let map = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: Double] ?? [:]
        guard let value = map[uid] else { return nil }
        return Float(min(max(value, 0), 1))
    }

    func forgetAll() {
        UserDefaults.standard.removeObject(forKey: defaultsKey)
    }
}

/// Small CoreAudio helpers, shared by the routing service.
enum AudioIO {

    static func defaultOutputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                                &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    static func volume(of device: AudioDeviceID) -> Float? {
        for element in [kAudioObjectPropertyElementMain, 1, 2] as [AudioObjectPropertyElement] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }

            var value: Float32 = 0
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr {
                return min(max(value, 0), 1)
            }
        }
        return nil
    }

    @discardableResult
    static func setVolume(_ level: Float, on device: AudioDeviceID) -> Bool {
        var applied = false
        for element in [kAudioObjectPropertyElementMain, 1, 2] as [AudioObjectPropertyElement] {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioObjectPropertyScopeOutput,
                mElement: element
            )
            guard AudioObjectHasProperty(device, &address) else { continue }

            var settable: DarwinBoolean = false
            guard AudioObjectIsPropertySettable(device, &address, &settable) == noErr,
                  settable.boolValue else { continue }

            var value = Float32(min(max(level, 0), 1))
            let size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectSetPropertyData(device, &address, 0, nil, size, &value) == noErr {
                applied = true
                // The main element covers everything; per-channel needs both.
                if element == kAudioObjectPropertyElementMain { return true }
            }
        }
        return applied
    }

    static func uid(of device: AudioDeviceID) -> String? {
        stringProperty(kAudioDevicePropertyDeviceUID, on: device)
    }

    static func name(of device: AudioDeviceID) -> String? {
        stringProperty(kAudioObjectPropertyName, on: device)
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector,
                                       on device: AudioDeviceID) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        // CoreAudio hands back a +1 retained CFStringRef, so take it as retained
        // rather than letting it leak on every poll.
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)

        guard status == noErr, let string = value?.takeRetainedValue() as String? else { return nil }
        return string.isEmpty ? nil : string
    }
}
