import SwiftUI

struct NotchRootView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var prefs: Preferences

    private var bodySize: CGSize { state.bodySize }
    private var shapeWidth: CGFloat { bodySize.width + Layout.flare * 2 }
    /// Collapsed always uses the tight notch radius; expanded follows the
    /// preference, because the "right" system radius has moved twice in two
    /// macOS releases and there's no API to ask.
    private var cornerRadius: CGFloat {
        state.mode == .open ? CGFloat(prefs.cornerRoundness) : Layout.bottomRadius
    }

    /// Re-evaluated on each change, so a transition *into* `.open` picks up the
    /// opening curve and a transition out picks up the closing one.
    private var shapeAnimation: Animation {
        state.mode == .open ? Motion.panelOpen : Motion.panelClose
    }

    var body: some View {
        VStack(spacing: 0) {
            surface
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Surface

    private var surface: some View {
        ZStack(alignment: .top) {
            filledBody
                .overlay(
                    NotchShape(topFlare: Layout.flare, bottomRadius: cornerRadius)
                        .stroke(borderColor, lineWidth: 1)
                )
                // No shadow while collapsed: the window frame hugs the notch
                // exactly (so it can't eat menu bar clicks) and there's no room
                // to draw one — nor any need, against a black notch.
                .shadow(color: .black.opacity(state.mode == .closed ? 0 : 0.45),
                        radius: state.mode == .closed ? 0 : 18,
                        y: state.mode == .closed ? 0 : 8)

            // Two frames on purpose. The inner one is the destination size and
            // is explicitly *not* animated: laying content out at every
            // intermediate width made labels re-wrap and controls shuffle on
            // every frame of the spring, and that churn is most of what read as
            // a "pop" rather than a grow. The outer frame animates and clips,
            // so the silhouette unfolds over content already sitting still in
            // its final position.
            //
            // Clipping with the notch shape rather than a rectangle matters
            // during the reveal — a square clip shows content in the rounded
            // corners before the shape has caught up.
            content
                .frame(width: bodySize.width, height: bodySize.height, alignment: .top)
                .animation(nil, value: bodySize)
                .clipShape(NotchShape(topFlare: 0, bottomRadius: cornerRadius))
        }
        .frame(width: shapeWidth, height: bodySize.height)
        .contentShape(NotchShape(topFlare: Layout.flare, bottomRadius: cornerRadius))
        .onTapGesture {
            if state.mode != .open { state.toggle() }
        }
        // NOTE: no `.dropDestination` here. Files dropped on the notch fell
        // straight through to the window behind it; drops are handled by
        // `NotchDropView` at the AppKit layer instead. Adding one back would
        // give AppKit two competing destinations in the same window.
        //
        // One spring, driven by everything that changes the silhouette, so the
        // shape never animates on two different curves at once.
        .animation(shapeAnimation, value: state.mode)
        .animation(NotchState.transition, value: state.tab)
        .animation(NotchState.transition, value: state.media.available)
        .animation(Motion.hover, value: state.isDropTargeted)
    }

    /// Solid black by default — that's what makes the collapsed state disappear
    /// into the physical notch. Material is opt-in for the expanded panel only,
    /// where picking up the system's Liquid Glass look actually helps.
    @ViewBuilder
    private var filledBody: some View {
        let shape = NotchShape(topFlare: Layout.flare, bottomRadius: cornerRadius)

        if prefs.usesTranslucentBody && state.mode == .open {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(0.45)))
        } else {
            shape.fill(Color.black)
        }
    }

    private var borderColor: Color {
        state.isDropTargeted ? Color.accentColor.opacity(0.9) : Color.white.opacity(0.10)
    }

    // MARK: - Content per mode

    @ViewBuilder
    private var content: some View {
        switch state.mode {
        case .closed:
            CollapsedContent(state: state, prefs: prefs)
                .transition(.opacity.animation(Motion.contentReveal))
        case .hud:
            HUDContent(state: state, battery: state.battery)
                .transition(.opacity.animation(Motion.contentReveal))
        case .open:
            ExpandedContent(state: state)
                .transition(.asymmetric(
                    insertion: Motion.panelContent.animation(Motion.contentReveal),
                    removal: .opacity.animation(Motion.contentHide)))
        }
    }
}

// MARK: - Collapsed

/// While collapsed the physical notch hides the middle, so the only visible
/// pixels are the slivers to its left and right. Album art goes left, a live
/// audio bar goes right — the Dynamic Island trick.
private struct CollapsedContent: View {
    @ObservedObject var state: NotchState
    @ObservedObject var prefs: Preferences

    var body: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: state.metrics.notchWidth - 4)
            trailing
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var leading: some View {
        switch state.collapsedPeek {
        case .meeting:
            Image(systemName: "calendar")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.leading, 10)
                .transition(.opacity)

        case .media:
            Artwork(image: state.media.artwork,
                    size: state.metrics.notchHeight - 12,
                    radius: 5)
                .padding(.leading, 8)
                .transition(.opacity)

        case .none:
            EmptyView()
        }
    }

    @ViewBuilder
    private var trailing: some View {
        switch state.collapsedPeek {
        case .meeting(let meeting):
            Text(meeting.countdown)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(meeting.isRunning ? Color.green : .white.opacity(0.85))
                .monospacedDigit()
                .lineLimit(1)
                .padding(.trailing, 10)
                .transition(.opacity)

        case .media:
            // Freeze the bars when the panel isn't actually on screen; a
            // repeatForever animation on a hidden window still burns CPU.
            AudioBars(active: state.media.isPlaying && state.isVisible,
                      levels: state.audioTap.isRunning ? state.audioTap.bands : nil)
                .frame(width: 16, height: state.metrics.notchHeight - 16)
                .padding(.trailing, 10)
                .transition(.opacity)

        case .none:
            EmptyView()
        }
    }
}

// MARK: - HUD

private struct HUDContent: View {
    @ObservedObject var state: NotchState
    @ObservedObject var battery: BatteryService

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: state.metrics.notchHeight)
            payload
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var payload: some View {
        switch state.hudPayload {
        case .charging(let percent, let plugged):
            HUDRow(symbol: plugged ? "bolt.fill" : "battery.50",
                   tint: plugged ? .green : .orange,
                   title: plugged ? "Charging" : "On Battery",
                   detail: battery.statusText) {
                BatteryGlyph(percent: percent, charging: battery.isCharging, width: 34)
                Text("\(percent)%")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }

        case .droppedFiles(let count):
            HUDRow(symbol: "tray.and.arrow.down.fill",
                   tint: .accentColor,
                   title: count == 1 ? "1 file on the shelf" : "\(count) files on the shelf",
                   detail: nil) { EmptyView() }

        case .deviceBattery(let name, let percent, let symbol):
            HUDRow(symbol: symbol,
                   tint: percent <= 10 ? .red : .orange,
                   title: name,
                   detail: "Battery low") {
                Text("\(percent)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }

        case .audioDevice(let name, let level, let restored):
            HUDRow(symbol: "hifispeaker",
                   tint: .accentColor,
                   title: name,
                   detail: restored ? "Volume restored" : "Output switched") {
                Text("\(Int((level * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.75))
                    .monospacedDigit()
            }

        case .none:
            HUDRow(symbol: "sparkles",
                   tint: .accentColor,
                   title: "NotchDeck ready",
                   detail: nil) { EmptyView() }
        }
    }
}

/// Every HUD is the same shape: icon, two lines of text, trailing accessory.
private struct HUDRow<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String?
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            accessory()
        }
    }
}

// MARK: - Expanded

private struct ExpandedContent: View {
    @ObservedObject var state: NotchState

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Color.white.opacity(0.08))

            // `.id` forces a fresh view per tab so the cross-fade actually has
            // two things to fade between, instead of SwiftUI diffing one pane
            // into the next and popping.
            pane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .id(state.tab)
                .transition(.opacity)
        }
    }

    /// The header straddles the physical notch: controls left and right,
    /// nothing in the middle where the camera housing sits.
    private var header: some View {
        HStack(spacing: 5) {
            ForEach(NotchTab.allCases) { tab in
                TabChip(tab: tab, selected: state.tab == tab) {
                    state.select(tab: tab)
                }
            }

            Spacer(minLength: state.metrics.notchWidth - 12)

            BatteryPill(battery: state.battery)

            Button(action: { state.close() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)
            .help("Close")
        }
        .padding(.horizontal, 14)
        .frame(height: max(state.metrics.notchHeight, 30))
    }

    @ViewBuilder
    private var pane: some View {
        switch state.tab {
        case .media:
            MediaPane(media: state.media)
        case .calendar:
            CalendarPane(calendar: state.calendar)
        case .shelf:
            ShelfPane(shelf: state.shelf,
                      convert: state.imageConvert,
                      isTargeted: state.isDropTargeted,
                      dragStage: state.dragStage)
        case .stats:
            StatsPane(stats: state.stats, bluetooth: state.bluetooth)
        case .terminal:
            TerminalPane(session: state.terminal)
        case .clipboard:
            ClipboardPane(clipboard: state.clipboard,
                          biometrics: state.biometrics,
                          prefs: state.prefs)
        case .desk:
            DeskPane(actions: state.systemActions,
                     login: state.loginItem,
                     biometrics: state.biometrics,
                     hotKeys: state.hotKeys,
                     displays: state.displays,
                     dock: state.dock,
                     prefs: state.prefs,
                     onDashboardChange: state.onDashboardChange,
                     onDockSurfacesChange: state.onDockSurfacesChange)
        case .claude:
            ClaudePane(claude: state.claude,
                       onLoginInTerminal: { state.startClaudeLogin() })
        }
    }
}

// MARK: - Small pieces

/// Collapses to icon-only when unselected so seven tabs still fit beside the notch.
private struct TabChip: View {
    let tab: NotchTab
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 10, weight: .semibold))
                if selected {
                    Text(tab.title)
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize()
                }
            }
            .foregroundStyle(selected ? Color.white
                             : Color.white.opacity(hovering ? 0.75 : 0.45))
            .padding(.horizontal, selected ? 9 : 6)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(selected ? Color.white.opacity(0.14)
                               : Color.white.opacity(hovering ? 0.07 : 0))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
        .help(tab.title)
    }
}

private struct BatteryPill: View {
    @ObservedObject var battery: BatteryService

    var body: some View {
        HStack(spacing: 6) {
            if battery.isCharging {
                Image(systemName: "bolt.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.green)
            }
            Text("\(battery.percent)%")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.8))
                .monospacedDigit()
            BatteryGlyph(percent: battery.percent, charging: battery.isCharging, width: 26)
        }
        .help(battery.statusText)
    }
}
