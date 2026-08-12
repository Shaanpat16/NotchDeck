import SwiftUI
import AppKit

/// The desktop widget stack. Read-only by design — the panel ignores mouse
/// events, so nothing here is a control.
struct DashboardView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var stats: StatsService
    @ObservedObject var battery: BatteryService
    @ObservedObject var media: MediaService
    @ObservedObject var calendar: CalendarService

    @State private var now = Date()

    private let clockTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(state: NotchState) {
        self.state = state
        self.stats = state.stats
        self.battery = state.battery
        self.media = state.media
        self.calendar = state.calendar
    }

    var body: some View {
        VStack(spacing: 10) {
            clock
            meeting
            nowPlaying
            metrics
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                )
        )
        .onReceive(clockTimer) { now = $0 }
    }

    // MARK: - Clock

    private var clock: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(now, format: .dateTime.hour().minute())
                .font(.system(size: 42, weight: .light, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()

            HStack(spacing: 6) {
                Text(now, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)

                Spacer()

                if battery.hasBattery {
                    HStack(spacing: 4) {
                        if battery.isCharging {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.green)
                        }
                        Text("\(battery.percent)%")
                            .font(.system(size: 11, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Cards

    private var meeting: some View {
        card {
            if let next = calendar.imminent ?? calendar.meetings.first {
                HStack(spacing: 9) {
                    Image(systemName: "calendar")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(next.isRunning ? Color.green : Color.accentColor)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(next.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text(next.isAllDay ? "All day" : "\(next.timeRange) · \(next.countdown)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
            } else {
                emptyLine(symbol: "calendar",
                          text: calendar.access == .granted ? "Nothing scheduled" : "Calendar not connected")
            }
        }
    }

    private var nowPlaying: some View {
        card {
            if media.available {
                HStack(spacing: 9) {
                    Artwork(image: media.artwork, size: 34, radius: 6)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media.title)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        Text(media.artist.isEmpty ? media.sourceName : media.artist)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if media.isPlaying {
                        Image(systemName: "waveform")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                emptyLine(symbol: "music.note", text: "Nothing playing")
            }
        }
    }

    private var metrics: some View {
        card {
            VStack(spacing: 9) {
                meter(label: "CPU",
                      value: stats.cpuUsage,
                      detail: "\(Int((stats.cpuUsage * 100).rounded()))%",
                      tint: stats.cpuUsage > 0.8 ? .orange : .accentColor)

                meter(label: "Memory",
                      value: stats.memoryUsage,
                      detail: ByteFormat.size(stats.memoryUsedBytes),
                      tint: stats.memoryUsage > 0.85 ? .orange : .purple)

                meter(label: "Disk",
                      value: diskUsed,
                      detail: "\(ByteFormat.size(stats.diskFreeBytes)) free",
                      tint: diskUsed > 0.9 ? .red : .teal)

                HStack(spacing: 10) {
                    rate(symbol: "arrow.down", text: ByteFormat.rate(stats.downloadBytesPerSecond))
                    rate(symbol: "arrow.up", text: ByteFormat.rate(stats.uploadBytesPerSecond))
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var diskUsed: Double {
        guard stats.diskTotalBytes > 0 else { return 0 }
        let used = stats.diskTotalBytes > stats.diskFreeBytes
            ? stats.diskTotalBytes - stats.diskFreeBytes
            : 0
        return min(Double(used) / Double(stats.diskTotalBytes), 1)
    }

    // MARK: - Pieces

    private func meter(label: String, value: Double, detail: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(detail)
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(tint)
                        .frame(width: geometry.size.width * CGFloat(min(max(value, 0), 1)))
                        .animation(Motion.value, value: value)
                }
            }
            .frame(height: 5)
        }
    }

    private func rate(symbol: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 10, design: .rounded))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func emptyLine(symbol: String, text: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 0)
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            )
    }
}
