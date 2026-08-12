import AppKit
import LocalAuthentication
import Combine

/// Touch ID (or Apple Watch / password fallback) for gating things inside
/// NotchDeck.
///
/// Worth being precise about what this is: it authenticates *you to this app*.
/// It is not Face ID, and Macs can't do Face ID — there's no TrueDepth camera
/// in any Mac, so there is nothing to build it on. What a Mac does have is a
/// Secure Enclave behind Touch ID, and `LocalAuthentication` is the supported
/// way to use it. Everything sensitive here goes through that.
final class BiometricService: ObservableObject {

    @Published private(set) var isUnlocked: Bool = false
    @Published private(set) var available: Bool = false
    @Published private(set) var methodLabel: String = "Touch ID"
    @Published private(set) var lastError: String?

    /// How long an unlock lasts before it lapses.
    private let unlockDuration: TimeInterval = 300
    private var relockWork: DispatchWorkItem?

    init() {
        refreshAvailability()
    }

    func refreshAvailability() {
        let context = LAContext()
        var error: NSError?

        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            available = true
            methodLabel = context.biometryType == .touchID ? "Touch ID" : "Biometrics"
            return
        }

        // No fingerprint reader (or none enrolled) — fall back to the login
        // password, which also covers Apple Watch unlock.
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            available = true
            methodLabel = "Password or Apple Watch"
            return
        }

        available = false
        methodLabel = "Unavailable"
        lastError = error?.localizedDescription
    }

    func unlock(reason: String, completion: ((Bool) -> Void)? = nil) {
        guard available else {
            completion?(false)
            return
        }

        let context = LAContext()
        context.localizedCancelTitle = "Cancel"

        var error: NSError?
        let policy: LAPolicy = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                         error: &error)
            ? .deviceOwnerAuthenticationWithBiometrics
            : .deviceOwnerAuthentication

        context.evaluatePolicy(policy, localizedReason: reason) { [weak self] success, evaluationError in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isUnlocked = success
                self.lastError = success ? nil : Self.friendly(evaluationError)
                if success { self.scheduleRelock() }
                completion?(success)
            }
        }
    }

    func lock() {
        relockWork?.cancel()
        relockWork = nil
        isUnlocked = false
    }

    private func scheduleRelock() {
        relockWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.relockWork = nil
            self?.isUnlocked = false
        }
        relockWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + unlockDuration, execute: work)
    }

    private static func friendly(_ error: Error?) -> String? {
        guard let error = error as? LAError else { return error?.localizedDescription }
        switch error.code {
        case .userCancel, .appCancel, .systemCancel: return nil
        case .userFallback: return "Cancelled"
        case .biometryNotEnrolled: return "No fingerprints enrolled in System Settings"
        case .biometryNotAvailable: return "This Mac has no Touch ID"
        case .biometryLockout: return "Too many attempts — unlock with your password first"
        default: return error.localizedDescription
        }
    }
}
