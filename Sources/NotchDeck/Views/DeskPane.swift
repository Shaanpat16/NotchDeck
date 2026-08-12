import SwiftUI
import AppKit

struct DeskPane: View {
    @ObservedObject var actions: SystemActionsService
    @ObservedObject var login: LoginItemService
    @ObservedObject var biometrics: BiometricService
    @ObservedObject var hotKeys: HotKeyService
    @ObservedObject var displays: DisplayProfileService
    @ObservedObject var dock: DockService
    @ObservedObject var prefs: Preferences
    /// Applying the dashboard preference needs the controller, not just the flag.
    var onDashboardChange: () -> Void = {}
    var onDockSurfacesChange: () -> Void = {}

    @State private var confirmingQuitAll = false
    @State private var confirmTimer: DispatchWorkItem?
    @State private var section: Section = .actions

    enum Section: String, CaseIterable, Identifiable {
        case actions, keys, dock, screens, look
        var id: String { rawValue }
        var title: String {
            switch self {
            case .actions: return "Actions"
            case .keys: return "Hotkeys"
            case .dock: return "Dock"
            case .screens: return "Displays"
            case .look: return "Look"
            }
        }
    }

    private let columns = [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 8)]

    var body: some View {
        VStack(spacing: 8) {
            segmentedPicker

            switch section {
            case .actions: actionsSection
            case .keys: HotKeysSection(hotKeys: hotKeys)
            case .dock: DockSection(dock: dock,
                                    prefs: prefs,
                                    onChange: onDockSurfacesChange)
            case .screens: DisplaysSection(displays: displays)
            case .look: LookSection(prefs: prefs,
                                    dock: dock,
                                    onDashboardChange: onDashboardChange,
                                    onDockSurfacesChange: onDockSurfacesChange)
            }
        }
        .onDisappear { hotKeys.cancelRecording() }
    }

    private var segmentedPicker: some View {
        HStack(spacing: 4) {
            ForEach(Section.allCases) { item in
                Button {
                    if section != item { hotKeys.cancelRecording() }
                    section = item
                } label: {
                    Text(item.title)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(section == item ? Color.white : .white.opacity(0.45))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(section == item
                                                   ? Color.white.opacity(0.14)
                                                   : Color.clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 8) {
            quitAllRow

            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 8) {
                    ActionTile(symbol: actions.keepingAwake ? "cup.and.saucer.fill" : "cup.and.saucer",
                               title: "Keep Awake",
                               subtitle: actions.keepingAwake ? "On" : "Off",
                               active: actions.keepingAwake) { actions.toggleKeepAwake() }

                    ActionTile(symbol: "eye",
                               title: "Hidden Files",
                               subtitle: actions.hiddenFilesShown ? "Shown" : "Hidden",
                               active: actions.hiddenFilesShown) { actions.toggleHiddenFiles() }

                    ActionTile(symbol: "circle.lefthalf.filled",
                               title: "Dark Mode",
                               subtitle: "Toggle") { actions.toggleDarkMode() }

                    ActionTile(symbol: "rectangle.on.rectangle.slash",
                               title: "Hide Others",
                               subtitle: "Clear the desk") { actions.hideAllOtherApps() }

                    ActionTile(symbol: "trash",
                               title: "Empty Trash",
                               subtitle: "Finder") { actions.emptyTrash() }

                    ActionTile(symbol: "eject",
                               title: "Eject Disks",
                               subtitle: "All removable") { actions.ejectAllDisks() }

                    ActionTile(symbol: "moon",
                               title: "Sleep Display",
                               subtitle: "Screen off") { actions.sleepDisplay() }

                    ActionTile(symbol: "lock",
                               title: "Lock Screen",
                               subtitle: "Log in again") { actions.lockScreen() }

                    ActionTile(symbol: "arrow.clockwise",
                               title: "Restart Finder",
                               subtitle: "When it sulks") { actions.restartFinder() }

                    ActionTile(symbol: "dock.rectangle",
                               title: "Restart Dock",
                               subtitle: "Fixes odd menus") { actions.restartDock() }

                    ActionTile(symbol: login.enabled ? "power.circle.fill" : "power.circle",
                               title: "Launch at Login",
                               subtitle: login.enabled ? "On" : "Off",
                               active: login.enabled) { login.toggle() }

                    ActionTile(symbol: "touchid",
                               title: "Lock Clipboard",
                               subtitle: biometrics.available
                                   ? (prefs.lockClipboard ? "Requires \(biometrics.methodLabel)" : "Off")
                                   : "No Touch ID",
                               active: prefs.lockClipboard) {
                        guard biometrics.available else { return }
                        prefs.lockClipboard.toggle()
                        if !prefs.lockClipboard { biometrics.lock() }
                    }

                    if prefs.lockClipboard && biometrics.isUnlocked {
                        ActionTile(symbol: "lock.fill",
                                   title: "Lock Now",
                                   subtitle: "Re-arm the lock") { biometrics.lock() }
                    }
                }
                .padding(.bottom, 2)
            }

            footer
        }
        .onAppear {
            actions.refreshApps()
            login.refresh()
        }
    }

    // MARK: - Quit all

    private var quitAllRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.square")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(confirmingQuitAll ? Color.red : .white.opacity(0.5))

            VStack(alignment: .leading, spacing: 1) {
                Text(confirmingQuitAll ? "Quit \(actions.quittableApps.count) apps?" : "Close all applications")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(confirmingQuitAll
                     ? "Anything with unsaved work will ask you first"
                     : appList)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if confirmingQuitAll {
                pill("Cancel", tint: .white.opacity(0.5)) { cancelConfirm() }
                pill("Quit all", tint: .red) {
                    actions.quitAllApps()
                    cancelConfirm()
                }
            } else {
                pill("Close all", tint: .white.opacity(0.7)) { beginConfirm() }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(confirmingQuitAll ? Color.red.opacity(0.14) : Color.white.opacity(0.06))
        )
        .animation(Motion.content, value: confirmingQuitAll)
    }

    private var appList: String {
        let names = actions.quittableApps.compactMap { $0.localizedName }
        if names.isEmpty { return "Nothing else is running" }
        return "\(names.count) running — " + names.prefix(4).joined(separator: ", ")
            + (names.count > 4 ? "…" : "")
    }

    private func beginConfirm() {
        actions.refreshApps()
        guard !actions.quittableApps.isEmpty else { return }
        confirmingQuitAll = true

        // Don't leave a red "Quit all" button armed forever.
        let work = DispatchWorkItem { confirmingQuitAll = false }
        confirmTimer?.cancel()
        confirmTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func cancelConfirm() {
        confirmTimer?.cancel()
        confirmTimer = nil
        confirmingQuitAll = false
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            if let status = actions.status {
                Text(status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            } else if let error = login.lastError {
                Text(error)
                    .font(.system(size: 9))
                    .foregroundStyle(.orange.opacity(0.9))
                    .lineLimit(1)
            } else if !login.isInApplicationsFolder {
                Text("Run from /Applications for Launch at Login to stick")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.35))
            }

            Spacer(minLength: 0)

            Button { actions.refreshApps() } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.4))
            }
            .buttonStyle(.plain)
            .help("Refresh running apps")
        }
        .frame(height: 12)
    }

    private func pill(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Hotkeys

private struct HotKeysSection: View {
    @ObservedObject var hotKeys: HotKeyService

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { hotKeys.enabled },
                                     set: { hotKeys.setEnabled($0) })) {
                    Text("Global hotkeys")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .toggleStyle(.checkbox)

                Spacer(minLength: 0)

                Button("Reset") { hotKeys.resetToDefaults() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.5))
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(HotKeyService.Action.allCases) { action in
                        row(for: action)
                    }
                }
            }

            Text("These work anywhere, and need no Accessibility permission.")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.3))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func row(for action: HotKeyService.Action) -> some View {
        let recording = hotKeys.recordingAction == action
        let taken = hotKeys.failures.contains(action)

        return HStack(spacing: 8) {
            Text(action.title)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.85))

            if taken && !recording {
                Text("in use by another app")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange.opacity(0.9))
            }

            Spacer(minLength: 8)

            Button {
                if recording {
                    hotKeys.cancelRecording()
                } else {
                    hotKeys.beginRecording(action)
                }
            } label: {
                Text(recording ? "Press keys…" : hotKeys.binding(for: action).display)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(recording ? Color.accentColor : .white.opacity(0.8))
                    .frame(minWidth: 76)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(recording ? 0.16 : 0.08))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!hotKeys.enabled)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
        .opacity(hotKeys.enabled ? 1 : 0.45)
    }
}

// MARK: - Dock

private struct DockSection: View {
    @ObservedObject var dock: DockService
    @ObservedObject var prefs: Preferences
    var onChange: () -> Void = {}

    private var wantsDock: Bool { prefs.dockDeck }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if wantsDock && !dock.trusted { permission }

            toggle("Check for updates",
                   detail: "Asks GitHub once a day, on launch, whether a newer version exists. It never downloads anything — it tells you and links to the release. This is the only network request NotchDeck makes on its own.",
                   isOn: Binding(get: { prefs.checkForUpdates },
                                 set: { prefs.checkForUpdates = $0 }))

            toggle("Split deck beside the Dock",
                   detail: "Recent downloads, shelf and clipboard in a strip glued to the Dock. Drop files on it, drag them out.",
                   isOn: Binding(get: { prefs.dockDeck },
                                 set: { prefs.dockDeck = $0; enable($0) }))

            if wantsDock { liveReadout }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            dock.refreshTrust()
        }
    }

    /// A live trace of what the preview logic sees. Dock reading has several
    /// places it can fail silently — permission, the AX traversal, matching an
    /// icon to a running app, finding its windows — and this says which.
    private var liveReadout: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: dock.trusted && !dock.items.isEmpty
                      ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(dock.trusted && !dock.items.isEmpty ? .green : .orange)

                Text(dock.items.isEmpty
                     ? (dock.trusted ? "Permission granted, 0 Dock icons read" : "No Accessibility permission")
                     : "\(dock.items.count) icons · \(dock.edge.rawValue) edge")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
            }

            Text(probe)
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.white.opacity(0.4))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Text("Point at a Dock icon and read the line above without clicking.")
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.25))
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
    }

    private var probe: String {
        dock.describe(at: NSEvent.mouseLocation)
    }

    /// Asking the moment you flip a switch beats a warning you have to notice.
    private func enable(_ on: Bool) {
        if on && !dock.trusted { dock.refreshTrust(prompting: true) }
        onChange()
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text("Accessibility permission needed")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
            }

            Text("The Dock can't be modified, so the deck works by reading where its icons are.")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)

            Text("Already ticked in Settings and this still says no? Two usual causes. macOS often only re-checks Accessibility when a process launches, so **Relaunch**. And ad-hoc signatures change every build, so a tick from an older build doesn't match this one — remove NotchDeck with the minus button, then add it again.")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.45))
                .fixedSize(horizontal: false, vertical: true)

            Text("running from \(dock.bundlePath)")
                .font(.system(size: 8, design: .monospaced))
                .foregroundStyle(.white.opacity(0.3))
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                pill("Request access") { dock.refreshTrust(prompting: true) }
                pill("Open Settings") { dock.openAccessibilitySettings() }
                pill("Recheck") { dock.refreshTrust(); onChange() }
                pill("Relaunch") { dock.relaunch() }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.13)))
    }

    private func toggle(_ title: String, detail: String, isOn: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle(isOn: isOn) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)

            Text(detail)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pill(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Displays

private struct DisplaysSection: View {
    @ObservedObject var displays: DisplayProfileService
    @State private var draftName: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TextField("Name this setup…", text: $draftName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.white.opacity(0.08))
                    )
                    .onSubmit { save() }

                Button("Save current") { save() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 4) {
                    if displays.applicable.isEmpty && displays.others.isEmpty {
                        Text("No saved setups yet. Arrange your monitors how you like them, then save.")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.35))
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ForEach(displays.applicable) { profile in
                        row(profile, available: true)
                    }

                    if !displays.others.isEmpty {
                        Text("For other monitors")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.3))
                            .padding(.top, 4)

                        ForEach(displays.others) { profile in
                            row(profile, available: false)
                        }
                    }
                }
            }

            if let status = displays.status {
                Text(status)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { displays.refreshAttached() }
    }

    private func save() {
        displays.save(name: draftName)
        draftName = ""
    }

    private func row(_ profile: DisplayProfileService.Profile, available: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: profile.displays.count > 1 ? "display.2" : "laptopcomputer")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(available ? 0.6 : 0.25))

            VStack(alignment: .leading, spacing: 1) {
                Text(profile.name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(available ? 0.9 : 0.4))
                    .lineLimit(1)
                Text(summary(profile))
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.3))
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if available {
                Button("Apply") { displays.apply(profile) }
                    .buttonStyle(.plain)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }

            Button {
                displays.delete(profile)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.35))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.05)))
    }

    private func summary(_ profile: DisplayProfileService.Profile) -> String {
        profile.displays
            .map { "\($0.width)×\($0.height)" }
            .joined(separator: ", ")
    }
}

// MARK: - Look

private struct LookSection: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject var dock: DockService
    var onDashboardChange: () -> Void = {}
    var onDockSurfacesChange: () -> Void = {}

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 12) {
            timing
            Divider().overlay(Color.white.opacity(0.08))
            surfaces
            Divider().overlay(Color.white.opacity(0.08))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Corner roundness")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Text("\(Int(prefs.cornerRoundness))")
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.white.opacity(0.5))
                        .monospacedDigit()
                }

                Slider(value: $prefs.cornerRoundness, in: 8...34)
                    .controlSize(.small)

                Text("macOS keeps changing what window corners look like — Tahoe made the radius depend on window contents, macOS 27 goes back to fixed. There's no API to ask, so this is a dial.")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.35))
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle(isOn: $prefs.translucentBody) {
                    Text("Translucent when expanded")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .toggleStyle(.checkbox)

                Text(reduceTransparency
                     ? "Ignored: Reduce Transparency is on in Accessibility settings."
                     : "Blurs whatever is behind the panel instead of solid black. The collapsed notch stays solid either way, so it still disappears into the hardware.")
                    .font(.system(size: 9))
                    .foregroundStyle(reduceTransparency ? .orange.opacity(0.8) : .white.opacity(0.35))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Timing

    private var timing: some View {
        VStack(alignment: .leading, spacing: 10) {
            slider(title: "Open after hovering",
                   value: $prefs.hoverDelay,
                   range: 0.05...1.0,
                   format: "%.2fs")

            slider(title: "Close after leaving",
                   value: $prefs.closeDelay,
                   range: 0.2...6.0,
                   format: "%.1fs")

            Text("Terminal, Claude, Clips and Desk ignore the close delay and stay open until you press Escape or ✕ — collapsing those while you're typing would be maddening.")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func slider(title: String,
                        value: Binding<Double>,
                        range: ClosedRange<Double>,
                        format: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.white.opacity(0.5))
                    .monospacedDigit()
            }
            Slider(value: value, in: range)
                .controlSize(.small)
        }
    }

    // MARK: - Other surfaces

    private var surfaces: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { prefs.radialMenu },
                                 set: { prefs.radialMenu = $0 })) {
                Text("Radial menu")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)

            Text("Hold ⌃⌥Space, flick toward an action, let go. Tap instead of holding to leave the wheel up and click.")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: Binding(get: { prefs.desktopDashboard },
                                 set: { prefs.desktopDashboard = $0; onDashboardChange() })) {
                Text("Desktop dashboard")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            .toggleStyle(.checkbox)

            Text("Widgets on the wallpaper, behind your windows. Never intercepts a click.")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.35))
                .fixedSize(horizontal: false, vertical: true)

            if prefs.desktopDashboard {
                HStack(spacing: 4) {
                    ForEach(DashboardController.Corner.allCases) { corner in
                        Button {
                            prefs.dashboardCorner = corner
                            onDashboardChange()
                        } label: {
                            Text(corner.title)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(prefs.dashboardCorner == corner
                                                 ? Color.white : .white.opacity(0.45))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(prefs.dashboardCorner == corner
                                                           ? Color.white.opacity(0.14)
                                                           : Color.white.opacity(0.05)))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }
}

// MARK: - Tile

private struct ActionTile: View {
    let symbol: String
    let title: String
    var subtitle: String = ""
    var active: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(active ? Color.accentColor : .white.opacity(0.65))
                    .frame(width: 16)

                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 8))
                            .foregroundStyle(.white.opacity(0.38))
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.12 : 0.06))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(active ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
