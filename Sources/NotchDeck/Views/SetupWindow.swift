import AppKit
import SwiftUI

/// The first thing a new user sees.
///
/// Until now the app's onboarding was "the notch is up there somewhere, and
/// there are some orange banners if you go looking". That works when you wrote
/// it. Handed to someone else, an `LSUIElement` app with no Dock icon and no
/// window is indistinguishable from an app that failed to launch.
///
/// So: a real window, shown once on first run and reachable forever after from
/// the menu bar. Three steps — what it is, what it needs, how to open it — and
/// a permissions step that reports live state rather than asking blind.
final class SetupWindowController: NSObject, NSWindowDelegate {

    private var window: NSWindow?
    private let permissions: PermissionsService
    private let onFinish: () -> Void

    init(permissions: PermissionsService, onFinish: @escaping () -> Void) {
        self.permissions = permissions
        self.onFinish = onFinish
    }

    func show() {
        if let window {
            // Already open — bring it forward instead of stacking a second one.
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            permissions.refresh()
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 560),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "NotchDeck Setup"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor.windowBackgroundColor
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()

        let view = SetupView(permissions: permissions) { [weak self] in
            self?.finish()
        }
        window.contentView = NSHostingView(rootView: view)

        self.window = window

        // An LSUIElement process is not in the Dock, so it cannot become active
        // on its own. Without this the window opens behind whatever you were
        // doing, which for a first-run window is the same as not opening.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func finish() {
        Preferences.shared.hasCompletedSetup = true
        onFinish()
        close()
    }

    func close() {
        window?.close()
        window = nil
    }

    func windowWillClose(_ notification: Notification) {
        // Closing with the red button counts as finishing. Re-showing this
        // every launch until a specific button is pressed would be nagging.
        Preferences.shared.hasCompletedSetup = true
        window = nil
    }
}

// MARK: - View

private struct SetupView: View {
    @ObservedObject var permissions: PermissionsService
    var onFinish: () -> Void

    @State private var step: Step = .welcome
    @State private var refreshTimer: Timer?

    enum Step: Int, CaseIterable {
        case welcome, access, using

        var title: String {
            switch self {
            case .welcome: return "Welcome"
            case .access:  return "Permissions"
            case .using:   return "Using it"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            progress

            Divider().opacity(0.5)

            Group {
                switch step {
                case .welcome: WelcomeStep()
                case .access:  AccessStep(permissions: permissions)
                case .using:   UsingStep()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(Motion.contentSwap)
            .animation(Motion.content, value: step)

            Divider().opacity(0.5)

            footer
        }
        .frame(minWidth: 620, minHeight: 560)
        .onAppear(perform: startPolling)
        .onDisappear(perform: stopPolling)
    }

    // MARK: Chrome

    private var progress: some View {
        HStack(spacing: 0) {
            ForEach(Array(Step.allCases.enumerated()), id: \.element) { index, item in
                HStack(spacing: 8) {
                    ZStack {
                        Circle()
                            .fill(index <= step.rawValue ? Color.accentColor : Color.secondary.opacity(0.25))
                            .frame(width: 20, height: 20)

                        if index < step.rawValue {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                        } else {
                            Text("\(index + 1)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(index == step.rawValue ? .white : .secondary)
                        }
                    }

                    Text(item.title)
                        .font(.system(size: 12, weight: index == step.rawValue ? .semibold : .regular))
                        .foregroundStyle(index == step.rawValue ? .primary : .secondary)
                }

                if index < Step.allCases.count - 1 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.2))
                        .frame(height: 1)
                        .padding(.horizontal, 10)
                }
            }
        }
        .animation(Motion.content, value: step)
        .padding(.horizontal, 26)
        .padding(.top, 26)
        .padding(.bottom, 16)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if step != .welcome {
                Button("Back") { back() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
            }

            Spacer(minLength: 0)

            if step == .access {
                // Nothing here is mandatory, and saying so removes the pressure
                // to grant things you haven't decided about yet.
                Text("You can skip any of these and change your mind later.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Button(step == .using ? "Done" : "Continue") { advance() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 16)
    }

    // MARK: Navigation

    private func advance() {
        if let next = Step(rawValue: step.rawValue + 1) {
            withAnimation(Motion.content) { step = next }
        } else {
            onFinish()
        }
    }

    private func back() {
        guard let previous = Step(rawValue: step.rawValue - 1) else { return }
        withAnimation(Motion.content) { step = previous }
    }

    // MARK: Live state

    /// Permissions are granted in System Settings, in another process, with no
    /// notification back to us. Polling while this window is open is what makes
    /// the ticks appear the moment you flip the switch over there, instead of
    /// requiring a Recheck button nobody should have to press.
    private func startPolling() {
        permissions.refresh()
        stopPolling()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            permissions.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func stopPolling() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }
}

// MARK: - Step 1

private struct WelcomeStep: View {
    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)

            // The actual app icon rather than a stand-in symbol. It's the
            // thing they'll be looking for in the menu bar and the Dock, so
            // showing it here is a small piece of teaching.
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 76, height: 76)

            VStack(spacing: 6) {
                Text("NotchDeck")
                    .font(.system(size: 26, weight: .semibold))
                Text("The space around your notch, put to work.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 10) {
                FeatureRow(symbol: "play.circle", title: "Media",
                           detail: "Now playing, artwork and controls without switching apps.")
                FeatureRow(symbol: "tray.full", title: "Shelf",
                           detail: "Drag files up to the notch to park them, drag them out anywhere.")
                FeatureRow(symbol: "doc.on.clipboard", title: "Clipboard",
                           detail: "Searchable history of what you've copied, with a Touch ID lock if you want one.")
                FeatureRow(symbol: "chart.bar", title: "Stats & battery",
                           detail: "CPU, memory, network, plus your AirPods and mouse charge.")
                FeatureRow(symbol: "terminal", title: "Terminal & Claude",
                           detail: "A real shell and a prompt box, one hover away.")
                FeatureRow(symbol: "dock.rectangle", title: "Split deck",
                           detail: "An optional strip beside your Dock for recent downloads and the shelf.")
            }
            .frame(maxWidth: 440, alignment: .leading)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 20)
    }
}

private struct FeatureRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .foregroundStyle(Color.accentColor)
                .frame(width: 20, alignment: .center)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Step 2

private struct AccessStep: View {
    @ObservedObject var permissions: PermissionsService

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("What NotchDeck needs, and why")
                    .font(.system(size: 16, weight: .semibold))
                Text("Each one switches on a specific feature. Nothing here is required — skip anything you're not sure about and the rest keeps working.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 30)
            .padding(.top, 22)
            .padding(.bottom, 14)

            ScrollView(.vertical) {
                VStack(spacing: 10) {
                    ForEach(PermissionsService.Kind.allCases) { kind in
                        PermissionRow(kind: kind, permissions: permissions)
                    }

                    if permissions.relaunchWouldHelp {
                        relaunchNote
                    }
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 20)
            }
        }
    }

    /// macOS only re-reads Accessibility when a process starts. Rather than
    /// bury that in a tooltip, surface it exactly when the state says it
    /// applies.
    private var relaunchNote: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.clockwise.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text("Restart to finish applying")
                    .font(.system(size: 12, weight: .semibold))
                Text("macOS only checks this when an app launches.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button("Restart NotchDeck") { permissions.relaunch() }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
        .transition(Motion.popIn)
        .animation(Motion.hud, value: permissions.relaunchWouldHelp)
    }
}

private struct PermissionRow: View {
    let kind: PermissionsService.Kind
    @ObservedObject var permissions: PermissionsService

    @State private var requesting = false

    private var state: PermissionsService.State { permissions.state(kind) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: kind.symbol)
                .font(.system(size: 15))
                .foregroundStyle(state.isGranted ? Color.green : Color.accentColor)
                .frame(width: 24, height: 24)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(kind.title)
                        .font(.system(size: 13, weight: .semibold))
                    statusBadge
                }

                Text(kind.purpose)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if case .unavailable(let reason) = state {
                    Text(reason)
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if state == .denied {
                    Text("Turned off, so \(kind.affects.lowercased()) won't work. Open Settings to change it.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

            controls
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(state.isGranted ? Color.green.opacity(0.35) : Color.primary.opacity(0.08),
                                lineWidth: 1)
                )
        )
        .animation(Motion.content, value: state)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch state {
        case .granted:
            Label("On", systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.green)
        case .denied:
            Label("Off", systemImage: "xmark.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
        case .unavailable:
            Label("Not yet", systemImage: "clock")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
        case .notDetermined:
            EmptyView()
        }
    }

    @ViewBuilder
    private var controls: some View {
        if state.isGranted {
            Button("Settings") { permissions.openSettings(for: kind) }
                .buttonStyle(.link)
                .font(.system(size: 11))
        } else {
            VStack(alignment: .trailing, spacing: 4) {
                Button(state == .denied ? "Open Settings" : "Allow") {
                    if state == .denied {
                        permissions.openSettings(for: kind)
                    } else {
                        requesting = true
                        permissions.request(kind) { requesting = false }
                    }
                }
                .disabled(requesting)

                // The honest caveat, shown only where it applies. Without it,
                // a second press that does nothing looks like a broken button.
                if kind.promptsOnlyOnce && state != .denied {
                    Text("Asks once")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Step 3

private struct UsingStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("How to open it")
                    .font(.system(size: 16, weight: .semibold))
                Text("NotchDeck has no Dock icon. It lives at the top of your screen and in the menu bar.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 12) {
                HowRow(symbol: "cursorarrow",
                       title: "Hover the notch",
                       detail: "Move the pointer onto the black area at the top of the screen. It opens after a moment, and closes 2.5 seconds after you move away — no matter which tab you're on. Both timings adjustable in Desk → Look.")

                HowRow(symbol: "menubar.arrow.up.rectangle",
                       title: "Use the menu bar icon",
                       detail: "Every tab, every switch, and this setup window again. If you ever lose the notch, it's here.")

                HowRow(symbol: "command",
                       title: "Set a hotkey",
                       detail: "Desk → Hotkeys assigns shortcuts to any tab, plus a hold-to-open radial menu at the pointer.")

                HowRow(symbol: "arrow.down.doc",
                       title: "Drag files onto it",
                       detail: "Drop anything on the notch to park it on the shelf. Drag back out to move it where you want.")

                HowRow(symbol: "power",
                       title: "Start it automatically",
                       detail: "Desk → Actions → Launch at Login, so it's there after a restart.")
            }

            Spacer(minLength: 0)

            HStack(spacing: 6) {
                Image(systemName: "lightbulb")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("Nothing leaves your Mac. Clipboard history and shelf files stay local, and any API key you add is stored in your login Keychain.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 22)
    }
}

private struct HowRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
