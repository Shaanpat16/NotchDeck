import SwiftUI
import AppKit

struct MediaPane: View {
    @ObservedObject var media: MediaService

    var body: some View {
        VStack(spacing: 8) {
            if media.available {
                player
            } else {
                placeholder
            }

            // Track info arrives permission-free over distributed notifications;
            // the scrubber and artwork are what Automation buys you.
            if media.available && media.permission != .granted {
                permissionStrip
            }
        }
        .onAppear { media.checkPermission(prompting: false) }
    }

    private var permissionStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "lock")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.orange)

            Text("Allow Automation for artwork, scrubbing and controls")
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)

            Spacer(minLength: 4)

            Button("Allow") { media.checkPermission(prompting: true) }
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.accentColor)

            Button("Settings") { media.openAutomationSettings() }
                .buttonStyle(.plain)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.orange.opacity(0.12)))
    }

    // MARK: - Player

    private var player: some View {
        HStack(spacing: 16) {
            Artwork(image: media.artwork, size: 104, radius: 10)
                .onTapGesture { media.revealPlayer() }

            VStack(alignment: .leading, spacing: 0) {
                Text(media.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
                    .padding(.top, 2)

                Spacer(minLength: 8)

                ScrubBar(progress: media.progress,
                         elapsed: media.elapsed,
                         duration: media.duration,
                         interactive: media.canScrub) { fraction in
                    media.seek(to: fraction * media.duration)
                }

                Spacer(minLength: 8)

                HStack(spacing: 14) {
                    CircleButton(symbol: "backward.fill", size: 30) { media.previousTrack() }
                    CircleButton(symbol: media.isPlaying ? "pause.fill" : "play.fill",
                                 size: 38, prominent: true) { media.playPause() }
                    CircleButton(symbol: "forward.fill", size: 30) { media.nextTrack() }

                    Spacer(minLength: 0)

                    if !media.sourceName.isEmpty {
                        Text(media.sourceName)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private var subtitle: String {
        let parts = [media.artist, media.album].filter { !$0.isEmpty }
        return parts.isEmpty ? "Unknown artist" : parts.joined(separator: " — ")
    }

    // MARK: - Placeholder

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: blocked ? "lock.shield" : "music.note.list")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.35))

            Text(blocked ? "Automation access needed" : "Nothing playing")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))

            Text(hint)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if blocked {
                HStack(spacing: 8) {
                    smallButton("Request access") { media.checkPermission(prompting: true) }
                    smallButton("Open Settings") { media.openAutomationSettings() }
                    smallButton("Retry") { media.refreshFromScript() }
                }
                .padding(.top, 2)
            }

            if let error = media.lastScriptError {
                Text(error)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.3))
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var blocked: Bool {
        media.permission == .denied || media.permission == .notDetermined
    }

    private var hint: String {
        switch media.permission {
        case .denied:
            return "System Settings → Privacy & Security → Automation → NotchDeck.\nRebuilding the app resets this, so you may need to re-tick it."
        case .notDetermined:
            return "macOS hasn't asked yet — hit Request access."
        case .noPlayerRunning:
            return "Open Music or Spotify and press play"
        default:
            return "Start something in Music or Spotify"
        }
    }

    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Scrub bar

private struct ScrubBar: View {
    let progress: Double
    let elapsed: Double
    let duration: Double
    var interactive: Bool = true
    let onSeek: (Double) -> Void

    @State private var dragFraction: Double?

    private var shown: Double { dragFraction ?? progress }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(Color.white.opacity(0.75))
                        .frame(width: max(0, min(CGFloat(shown), 1)) * width)
                }
                .frame(height: 4)
                .frame(maxHeight: .infinity, alignment: .center)
                .contentShape(Rectangle())
                .allowsHitTesting(interactive)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            guard width > 0 else { return }
                            dragFraction = Double(min(max(value.location.x / width, 0), 1))
                        }
                        .onEnded { value in
                            guard width > 0, duration > 0 else { dragFraction = nil; return }
                            let fraction = Double(min(max(value.location.x / width, 0), 1))
                            onSeek(fraction)
                            dragFraction = nil
                        }
                )
            }
            .frame(height: 12)

            HStack {
                Text(Self.time(shown * duration))
                Spacer()
                Text(Self.time(duration))
            }
            .font(.system(size: 9, design: .rounded))
            .foregroundStyle(.white.opacity(0.4))
            .monospacedDigit()
        }
    }

    private static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
