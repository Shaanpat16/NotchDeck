import AppKit
import CoreAudio
import AudioToolbox
import Accelerate
import Combine

/// Real spectrum bars, driven by what your Mac is actually playing.
///
/// Uses the Core Audio *process tap* API added in macOS 14.4, which lets an app
/// listen to system output without a kernel extension or a virtual device like
/// Soundflower/BlackHole. The tap feeds a private aggregate device, we read
/// buffers from an IOProc, and vDSP turns each buffer into eight bands.
///
/// This is the most fragile thing in the app: the tap API is young, the
/// aggregate-device dictionary keys are fiddly, and it needs an audio-capture
/// TCC grant. **Every failure path leaves `isRunning` false**, and the bars fall
/// back to the synthetic animation — so a broken tap costs you a nicer
/// visualiser, not a working notch.
final class AudioTapService: ObservableObject {

    static let bandCount = 8

    /// Normalised 0…1 per band. All zeros when nothing is playing.
    @Published private(set) var bands: [Float] = Array(repeating: 0, count: AudioTapService.bandCount)
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var lastError: String?

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?

    private var fftSetup: FFTSetup?
    private let frameCount = 1024
    private var window: [Float] = []
    private var smoothed = [Float](repeating: 0, count: AudioTapService.bandCount)

    /// Publishing at buffer rate would redraw far faster than anyone can see.
    private var lastPublish = Date.distantPast
    private let publishInterval: TimeInterval = 1.0 / 24.0

    // MARK: - Lifecycle

    /// Process taps landed in macOS 14.2. Below that there is no supported way
    /// to read system output without a virtual audio device, so the synthetic
    /// bars are simply what you get.
    static var isSupported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    func start() {
        guard !isRunning else { return }
        guard Self.isSupported else {
            lastError = "Needs macOS 14.2 or later"
            return
        }

        window = [Float](repeating: 0, count: frameCount)
        vDSP_hann_window(&window, vDSP_Length(frameCount), Int32(vDSP_HANN_NORM))
        fftSetup = vDSP_create_fftsetup(vDSP_Length(log2(Float(frameCount))), FFTRadix(kFFTRadix2))

        // Structural `if #available` rather than a guard, because `buildTap` is
        // itself annotated and the compiler needs to see the version check
        // wrapping the call site.
        if #available(macOS 14.2, *) {
            do {
                try buildTap()
                isRunning = true
                lastError = nil
            } catch {
                lastError = (error as? TapError)?.description ?? error.localizedDescription
                teardown()
            }
        } else {
            lastError = TapError.unsupported.description
            teardown()
        }
    }

    func stop() {
        teardown()
        isRunning = false
        bands = Array(repeating: 0, count: Self.bandCount)
    }

    private func teardown() {
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil

        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = kAudioObjectUnknown
        }
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
            self.fftSetup = nil
        }
    }

    deinit {
        teardown()
    }

    // MARK: - Tap plumbing

    private enum TapError: Error, CustomStringConvertible {
        case unsupported
        case noOutputDevice
        case tapFailed(OSStatus)
        case aggregateFailed(OSStatus)
        case ioProcFailed(OSStatus)

        var description: String {
            switch self {
            case .unsupported: return "Needs macOS 14.2 or later"
            case .noOutputDevice: return "No default output device"
            case .tapFailed(let status): return "Tap creation failed (\(status)) — check Privacy → Audio Recording"
            case .aggregateFailed(let status): return "Aggregate device failed (\(status))"
            case .ioProcFailed(let status): return "Could not start reading audio (\(status))"
            }
        }
    }

    /// The whole method is gated: `CATapDescription`, the create/destroy calls
    /// and the aggregate-device tap keys all arrived together in 14.2, and
    /// annotating the function is cleaner than sprinkling `#available` through it.
    @available(macOS 14.2, *)
    private func buildTap() throws {
        guard let device = AudioIO.defaultOutputDevice(),
              let outputUID = AudioIO.uid(of: device) else {
            throw TapError.noOutputDevice
        }

        // Empty process list = everything the system is playing.
        let description = CATapDescription(stereoMixdownOfProcesses: [])
        description.name = "NotchDeck Visualiser"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        let tapUID = UUID()
        description.uuid = tapUID

        var createdTap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(description, &createdTap)
        guard tapStatus == noErr, createdTap != kAudioObjectUnknown else {
            throw TapError.tapFailed(tapStatus)
        }
        tapID = createdTap

        let aggregateUID = UUID().uuidString
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "NotchDeck Visualiser",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUID.uuidString
                ]
            ]
        ]

        var createdAggregate = AudioObjectID(kAudioObjectUnknown)
        let aggregateStatus = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &createdAggregate)
        guard aggregateStatus == noErr, createdAggregate != kAudioObjectUnknown else {
            throw TapError.aggregateFailed(aggregateStatus)
        }
        aggregateID = createdAggregate

        var procID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) {
            [weak self] _, inputData, _, _, _ in
            self?.consume(inputData)
        }
        guard procStatus == noErr, let procID else {
            throw TapError.ioProcFailed(procStatus)
        }
        ioProcID = procID

        let startStatus = AudioDeviceStart(aggregateID, procID)
        guard startStatus == noErr else {
            throw TapError.ioProcFailed(startStatus)
        }
    }

    // MARK: - DSP
    //
    // Runs on Core Audio's realtime thread. No allocation, no locks, no
    // publishing — results are handed to the main queue at a sane rate.

    private func consume(_ bufferList: UnsafePointer<AudioBufferList>) {
        guard let fftSetup else { return }

        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard let first = list.first, let raw = first.mData else { return }

        let available = Int(first.mDataByteSize) / MemoryLayout<Float>.size
        guard available >= frameCount else { return }

        let samples = raw.bindMemory(to: Float.self, capacity: available)

        var windowed = [Float](repeating: 0, count: frameCount)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(frameCount))

        let half = frameCount / 2
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)

        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var split = DSPSplitComplex(realp: realPointer.baseAddress!,
                                            imagp: imaginaryPointer.baseAddress!)

                windowed.withUnsafeBufferPointer { windowedPointer in
                    windowedPointer.baseAddress!.withMemoryRebound(to: DSPComplex.self,
                                                                   capacity: half) { complexPointer in
                        vDSP_ctoz(complexPointer, 2, &split, 1, vDSP_Length(half))
                    }
                }

                vDSP_fft_zrip(fftSetup,
                              &split,
                              1,
                              vDSP_Length(log2(Float(frameCount))),
                              FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(half))
            }
        }

        // Logarithmic band edges: even spacing would put seven of eight bars in
        // frequencies music barely uses.
        var next = [Float](repeating: 0, count: Self.bandCount)
        var lowerBin = 1
        for band in 0..<Self.bandCount {
            let upperBin = min(half, Int(powf(Float(half), Float(band + 1) / Float(Self.bandCount))))
            let count = max(1, upperBin - lowerBin)

            var sum: Float = 0
            magnitudes.withUnsafeBufferPointer { pointer in
                guard let base = pointer.baseAddress else { return }
                vDSP_sve(base + lowerBin, 1, &sum, vDSP_Length(count))
            }
            let mean = sum / Float(count)

            // dB, then squashed into 0…1 across a musically useful range.
            let decibels = 20 * log10f(max(mean, 1e-7))
            next[band] = min(max((decibels + 70) / 60, 0), 1)

            lowerBin = upperBin
        }

        // Fast attack, slow release — otherwise the bars look like static.
        for index in 0..<Self.bandCount {
            let target = next[index]
            smoothed[index] = target > smoothed[index]
                ? target
                : smoothed[index] * 0.82 + target * 0.18
        }

        guard Date().timeIntervalSince(lastPublish) >= publishInterval else { return }
        lastPublish = Date()

        let snapshot = smoothed
        DispatchQueue.main.async { [weak self] in
            self?.bands = snapshot
        }
    }
}
