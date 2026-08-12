import AppKit
import Carbon.HIToolbox
import Combine

/// System-wide hotkeys via Carbon's `RegisterEventHotKey`.
///
/// Carbon, in 2026, on purpose. It is the only hotkey API that needs no
/// Accessibility permission — a `CGEventTap` would work too but demands a TCC
/// grant that resets on every rebuild of an ad-hoc signed app. It is also
/// completely untouched by the macOS 27 menu bar rewrite that broke every menu
/// bar utility, which matters here: if Apple's new notch-overflow management
/// buries our status item, hotkeys become the way in.
final class HotKeyService: ObservableObject {

    enum Action: String, CaseIterable, Identifiable {
        case toggle, clipboard, claude, terminal, desk, radial
        var id: String { rawValue }

        var title: String {
            switch self {
            case .toggle: return "Toggle notch"
            case .clipboard: return "Clipboard history"
            case .claude: return "Ask Claude"
            case .terminal: return "Terminal"
            case .desk: return "Desk controls"
            case .radial: return "Radial menu (hold)"
            }
        }

        /// Control-Option combinations, chosen because almost nothing else uses
        /// them — Command-based ones collide with app shortcuts constantly.
        var defaultBinding: Binding {
            let controlOption = NSEvent.ModifierFlags([.control, .option])
            switch self {
            case .toggle: return Binding(keyCode: UInt32(kVK_ANSI_N), flags: controlOption)
            case .clipboard: return Binding(keyCode: UInt32(kVK_ANSI_V), flags: controlOption)
            case .claude: return Binding(keyCode: UInt32(kVK_ANSI_C), flags: controlOption)
            case .terminal: return Binding(keyCode: UInt32(kVK_ANSI_T), flags: controlOption)
            case .desk: return Binding(keyCode: UInt32(kVK_ANSI_D), flags: controlOption)
            case .radial: return Binding(keyCode: UInt32(kVK_Space), flags: controlOption)
            }
        }
    }

    struct Binding: Equatable {
        var keyCode: UInt32
        var modifiers: UInt32

        init(keyCode: UInt32, modifiers: UInt32) {
            self.keyCode = keyCode
            self.modifiers = modifiers
        }

        init(keyCode: UInt32, flags: NSEvent.ModifierFlags) {
            self.keyCode = keyCode
            self.modifiers = Binding.carbonModifiers(from: flags)
        }

        /// At least one non-shift modifier, or the hotkey would swallow normal typing.
        var isUsable: Bool {
            modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
        }

        static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
            var result: UInt32 = 0
            if flags.contains(.command) { result |= UInt32(cmdKey) }
            if flags.contains(.option) { result |= UInt32(optionKey) }
            if flags.contains(.control) { result |= UInt32(controlKey) }
            if flags.contains(.shift) { result |= UInt32(shiftKey) }
            return result
        }

        var display: String {
            var text = ""
            if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
            if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
            if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
            if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
            return text + KeyNames.name(for: keyCode)
        }
    }

    @Published private(set) var bindings: [Action: Binding] = [:]
    @Published private(set) var enabled: Bool = true
    @Published private(set) var failures: Set<Action> = []

    /// Called on the main thread when a hotkey fires.
    var onAction: ((Action) -> Void)?

    /// Fired when the combination is *released*. The radial menu needs this:
    /// hold to summon the wheel, release over a wedge to pick it.
    var onRelease: ((Action) -> Void)?

    private var registered: [UInt32: (action: Action, ref: EventHotKeyRef)] = [:]
    private var eventHandler: EventHandlerRef?
    private let signature: OSType = 0x4E544348  // 'NTCH'

    // MARK: - Lifecycle

    init() {
        loadBindings()
        enabled = UserDefaults.standard.object(forKey: "hotKeysEnabled") as? Bool ?? true
    }

    func start() {
        installHandlerIfNeeded()
        reregisterAll()
    }

    func stop() {
        unregisterAll()
        if let eventHandler {
            RemoveEventHandler(eventHandler)
            self.eventHandler = nil
        }
    }

    func setEnabled(_ on: Bool) {
        enabled = on
        UserDefaults.standard.set(on, forKey: "hotKeysEnabled")
        if on { start() } else { unregisterAll() }
    }

    func binding(for action: Action) -> Binding {
        bindings[action] ?? action.defaultBinding
    }

    func setBinding(_ binding: Binding, for action: Action) {
        guard binding.isUsable else { return }
        bindings[action] = binding
        saveBindings()
        reregisterAll()
    }

    func resetToDefaults() {
        bindings = [:]
        saveBindings()
        reregisterAll()
    }

    // MARK: - Recording
    //
    // Carbon hotkeys fire ahead of local event monitors, so the existing
    // registrations are torn down while recording — otherwise pressing a
    // combination that's already bound would trigger the action instead of
    // being captured.

    @Published private(set) var recordingAction: Action?
    private var recordMonitor: Any?

    func beginRecording(_ action: Action) {
        cancelRecording(restore: false)
        unregisterAll()
        recordingAction = action

        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }

            if event.keyCode == UInt16(kVK_Escape) {
                self.cancelRecording(restore: true)
                return nil
            }

            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let binding = Binding(keyCode: UInt32(event.keyCode), flags: flags)

            if binding.isUsable {
                self.bindings[action] = binding
                self.saveBindings()
            }
            self.cancelRecording(restore: true)
            return nil
        }
    }

    func cancelRecording(restore: Bool = true) {
        if let recordMonitor {
            NSEvent.removeMonitor(recordMonitor)
            self.recordMonitor = nil
        }
        recordingAction = nil
        if restore { reregisterAll() }
    }

    // MARK: - Registration

    private func installHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        // Both kinds: pressed drives the ordinary actions, released is what
        // makes hold-to-summon possible for the radial menu.
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                          eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                          eventKind: UInt32(kEventHotKeyReleased))
        ]
        InstallEventHandler(GetApplicationEventTarget(),
                            notchDeckHotKeyHandler,
                            2,
                            &specs,
                            Unmanaged.passUnretained(self).toOpaque(),
                            &eventHandler)
    }

    private func unregisterAll() {
        for (_, entry) in registered {
            UnregisterEventHotKey(entry.ref)
        }
        registered = [:]
    }

    private func reregisterAll() {
        unregisterAll()
        guard enabled else { return }
        installHandlerIfNeeded()

        var problems: Set<Action> = []

        for (index, action) in Action.allCases.enumerated() {
            let binding = self.binding(for: action)
            guard binding.isUsable else { problems.insert(action); continue }

            let identifier = UInt32(index + 1)
            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: signature, id: identifier)

            let status = RegisterEventHotKey(binding.keyCode,
                                             binding.modifiers,
                                             hotKeyID,
                                             GetApplicationEventTarget(),
                                             0,
                                             &ref)

            // Non-zero usually means another app already owns that combination.
            if status == noErr, let ref {
                registered[identifier] = (action, ref)
            } else {
                problems.insert(action)
            }
        }

        failures = problems
    }

    fileprivate func fire(_ identifier: UInt32, released: Bool) {
        guard let entry = registered[identifier] else { return }
        if released {
            onRelease?(entry.action)
        } else {
            onAction?(entry.action)
        }
    }

    // MARK: - Persistence

    private func loadBindings() {
        guard let stored = UserDefaults.standard.dictionary(forKey: "hotKeyBindings") as? [String: [String: Int]] else {
            return
        }
        var loaded: [Action: Binding] = [:]
        for (key, value) in stored {
            guard let action = Action(rawValue: key),
                  let keyCode = value["keyCode"],
                  let modifiers = value["modifiers"] else { continue }
            loaded[action] = Binding(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers))
        }
        bindings = loaded
    }

    private func saveBindings() {
        var stored: [String: [String: Int]] = [:]
        for (action, binding) in bindings {
            stored[action.rawValue] = ["keyCode": Int(binding.keyCode),
                                       "modifiers": Int(binding.modifiers)]
        }
        UserDefaults.standard.set(stored, forKey: "hotKeyBindings")
    }
}

/// Carbon calls back into a plain C function, so this lives at file scope with
/// the service passed through as `userData`.
private func notchDeckHotKeyHandler(_ nextHandler: EventHandlerCallRef?,
                                    _ event: EventRef?,
                                    _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return noErr }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(event,
                                   EventParamName(kEventParamDirectObject),
                                   EventParamType(typeEventHotKeyID),
                                   nil,
                                   MemoryLayout<EventHotKeyID>.size,
                                   nil,
                                   &hotKeyID)
    guard status == noErr else { return noErr }

    let released = GetEventKind(event) == UInt32(kEventHotKeyReleased)
    let service = Unmanaged<HotKeyService>.fromOpaque(userData).takeUnretainedValue()
    DispatchQueue.main.async { service.fire(hotKeyID.id, released: released) }
    return noErr
}

/// Virtual key code → the glyph you'd expect to see in a menu.
enum KeyNames {
    private static let table: [UInt32: String] = [
        UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C",
        UInt32(kVK_ANSI_D): "D", UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F",
        UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H", UInt32(kVK_ANSI_I): "I",
        UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
        UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O",
        UInt32(kVK_ANSI_P): "P", UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R",
        UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T", UInt32(kVK_ANSI_U): "U",
        UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
        UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
        UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2",
        UInt32(kVK_ANSI_3): "3", UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5",
        UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7", UInt32(kVK_ANSI_8): "8",
        UInt32(kVK_ANSI_9): "9",
        UInt32(kVK_Space): "Space", UInt32(kVK_Return): "↩", UInt32(kVK_Tab): "⇥",
        UInt32(kVK_Escape): "⎋", UInt32(kVK_Delete): "⌫",
        UInt32(kVK_ANSI_Grave): "`", UInt32(kVK_ANSI_Minus): "-",
        UInt32(kVK_ANSI_Equal): "=", UInt32(kVK_ANSI_LeftBracket): "[",
        UInt32(kVK_ANSI_RightBracket): "]", UInt32(kVK_ANSI_Backslash): "\\",
        UInt32(kVK_ANSI_Semicolon): ";", UInt32(kVK_ANSI_Quote): "'",
        UInt32(kVK_ANSI_Comma): ",", UInt32(kVK_ANSI_Period): ".",
        UInt32(kVK_ANSI_Slash): "/",
        UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→",
        UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3",
        UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6",
        UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9",
        UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12"
    ]

    static func name(for keyCode: UInt32) -> String {
        table[keyCode] ?? "Key \(keyCode)"
    }
}
