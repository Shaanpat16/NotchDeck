import SwiftUI
import AppKit

// MARK: - Artwork

struct Artwork: View {
    let image: NSImage?
    let size: CGFloat
    var radius: CGFloat = 8

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.05)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.36, weight: .medium))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 0.5)
        )
    }
}

// MARK: - Audio bars

/// Four bars that bounce while audio is playing and flatten when paused.
///
/// The bounce comes from flipping `animating` once on appear while a
/// `repeatForever(autoreverses:)` animation is attached — the classic SwiftUI
/// idiom for a perpetual loop. `.id(active)` rebuilds the stack when playback
/// starts or stops so `onAppear` fires again.
struct AudioBars: View {
    let active: Bool
    /// Real spectrum from the audio tap. When nil, the synthetic animation runs.
    var levels: [Float]? = nil

    @State private var animating = false

    private let peaks: [CGFloat] = [0.45, 0.95, 0.62, 0.82]

    var body: some View {
        if let levels, !levels.isEmpty, active {
            live(levels)
        } else {
            synthetic
        }
    }

    // MARK: - Real spectrum

    /// Four bars from eight bands — the collapsed sliver is 16pt wide, so the
    /// spectrum is folded in pairs rather than drawn at full resolution.
    private func live(_ levels: [Float]) -> some View {
        let folded = stride(from: 0, to: levels.count, by: 2).map { index -> CGFloat in
            let pair = levels[index..<min(index + 2, levels.count)]
            return CGFloat(pair.reduce(0, +) / Float(pair.count))
        }

        return GeometryReader { geometry in
            HStack(alignment: .center, spacing: 2) {
                ForEach(folded.indices, id: \.self) { index in
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(height: max(2, geometry.size.height * min(folded[index], 1)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            // Short, so it tracks the music rather than lagging behind it.
            .animation(Motion.value, value: folded)
        }
    }

    // MARK: - Synthetic fallback

    private var synthetic: some View {
        GeometryReader { geometry in
            HStack(alignment: .center, spacing: 2) {
                ForEach(peaks.indices, id: \.self) { index in
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(height: barHeight(for: index, in: geometry.size.height))
                        // A perpetually repeating animation is exactly what
                        // Reduce Motion is meant to stop, so the bars hold
                        // still and let the height values speak instead.
                        .animation(
                            active && !Motion.reduced
                            ? .easeInOut(duration: 0.34 + Double(index) * 0.07)
                                .repeatForever(autoreverses: true)
                            : Motion.content,
                            value: animating
                        )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .id(active)
            .onAppear { animating = true }
            .onDisappear { animating = false }
        }
    }

    private func barHeight(for index: Int, in total: CGFloat) -> CGFloat {
        guard active else { return max(2, total * 0.16) }
        return max(2, total * (animating ? peaks[index] : 0.2))
    }
}

// MARK: - Battery glyph

struct BatteryGlyph: View {
    let percent: Int
    let charging: Bool
    var width: CGFloat = 28

    private var height: CGFloat { width * 0.48 }

    private var fillColor: Color {
        if charging { return .green }
        if percent <= 10 { return .red }
        if percent <= 20 { return .orange }
        return .white.opacity(0.85)
    }

    var body: some View {
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: height * 0.3, style: .continuous)
                    .stroke(Color.white.opacity(0.45), lineWidth: 1)

                RoundedRectangle(cornerRadius: height * 0.22, style: .continuous)
                    .fill(fillColor)
                    .padding(1.8)
                    .frame(width: max(2, (width - 3.6) * CGFloat(percent) / 100))
                    .animation(Motion.value, value: percent)
            }
            .frame(width: width, height: height)

            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.45))
                .frame(width: 1.5, height: height * 0.36)
        }
    }
}

// MARK: - Ring gauge

struct RingGauge: View {
    let value: Double          // 0…1
    let label: String
    let caption: String
    var tint: Color = .accentColor
    var size: CGFloat = 52

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.12), lineWidth: 5)

                Circle()
                    .trim(from: 0, to: max(0.001, min(value, 1)))
                    .stroke(tint, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(Motion.value, value: value)

                Text("\(Int((value * 100).rounded()))")
                    .font(.system(size: size * 0.28, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
            .frame(width: size, height: size)

            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))

            Text(caption)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
        }
    }
}

// MARK: - Sparkline

struct Sparkline: View {
    let values: [Double]
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let count = max(values.count - 1, 1)
            let step = width / CGFloat(count)

            ZStack {
                Path { path in
                    guard !values.isEmpty else { return }
                    path.move(to: CGPoint(x: 0, y: height * (1 - clamp(values[0]))))
                    for index in values.indices.dropFirst() {
                        path.addLine(to: CGPoint(x: CGFloat(index) * step,
                                                 y: height * (1 - clamp(values[index]))))
                    }
                }
                .stroke(tint.opacity(0.9), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))

                Path { path in
                    guard !values.isEmpty else { return }
                    path.move(to: CGPoint(x: 0, y: height))
                    path.addLine(to: CGPoint(x: 0, y: height * (1 - clamp(values[0]))))
                    for index in values.indices.dropFirst() {
                        path.addLine(to: CGPoint(x: CGFloat(index) * step,
                                                 y: height * (1 - clamp(values[index]))))
                    }
                    path.addLine(to: CGPoint(x: width, y: height))
                    path.closeSubpath()
                }
                .fill(
                    LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.0)],
                                   startPoint: .top, endPoint: .bottom)
                )
            }
        }
    }

    private func clamp(_ value: Double) -> CGFloat {
        CGFloat(min(max(value, 0), 1))
    }
}

// MARK: - Stat card chrome

struct StatCard<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white.opacity(0.4))
                .kerning(0.6)
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.06))
        )
    }
}

// MARK: - Circular icon button

struct CircleButton: View {
    let symbol: String
    var size: CGFloat = 30
    var prominent: Bool = false
    let action: () -> Void

    @State private var pressed = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: prominent ? size * 0.42 : size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(
                    Circle().fill(Color.white.opacity(prominent ? 0.18 : 0.09))
                )
                .scaleEffect(pressed ? 0.88 : 1)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(Motion.hover) { pressed = hovering }
        }
    }
}
