import SwiftUI

struct StatsPane: View {
    @ObservedObject var stats: StatsService
    @ObservedObject var bluetooth: BluetoothService

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                cpuCard
                memoryCard
                networkCard
                diskCard
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !bluetooth.devices.isEmpty {
                devicesRow
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bluetooth devices

    private var devicesRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(bluetooth.devices) { device in
                    DeviceChip(device: device)
                }
            }
        }
        .frame(height: 26)
    }

    // MARK: - CPU

    private var cpuCard: some View {
        StatCard(title: "CPU") {
            VStack(spacing: 4) {
                HStack {
                    Text("\(Int((stats.cpuUsage * 100).rounded()))%")
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    Spacer()
                }
                Sparkline(values: stats.cpuHistory, tint: cpuTint)
                    .frame(height: 34)
                Text("last 60s")
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.35))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var cpuTint: Color {
        if stats.cpuUsage > 0.85 { return .red }
        if stats.cpuUsage > 0.6 { return .orange }
        return .accentColor
    }

    // MARK: - Memory

    private var memoryCard: some View {
        StatCard(title: "Memory") {
            VStack {
                Spacer(minLength: 0)
                RingGauge(value: stats.memoryUsage,
                          label: ByteFormat.size(stats.memoryUsedBytes),
                          caption: "of \(ByteFormat.size(stats.memoryTotalBytes))",
                          tint: stats.memoryUsage > 0.85 ? .orange : .purple,
                          size: 50)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Network

    private var networkCard: some View {
        StatCard(title: "Network") {
            VStack(alignment: .leading, spacing: 10) {
                Spacer(minLength: 0)
                rateRow(symbol: "arrow.down",
                        tint: .blue,
                        text: ByteFormat.rate(stats.downloadBytesPerSecond))
                rateRow(symbol: "arrow.up",
                        tint: .green,
                        text: ByteFormat.rate(stats.uploadBytesPerSecond))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func rateRow(symbol: String, tint: Color, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 12)
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.9))
                .monospacedDigit()
                .lineLimit(1)
        }
    }

    // MARK: - Disk

    private var diskCard: some View {
        StatCard(title: "Disk") {
            VStack(alignment: .leading, spacing: 8) {
                Spacer(minLength: 0)

                Text(ByteFormat.size(stats.diskFreeBytes))
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text("free of \(ByteFormat.size(stats.diskTotalBytes))")
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.4))
                    .lineLimit(1)

                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.12))
                        Capsule()
                            .fill(usedFraction > 0.9 ? Color.red : Color.teal)
                            .frame(width: geometry.size.width * CGFloat(usedFraction))
                    }
                }
                .frame(height: 5)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var usedFraction: Double {
        guard stats.diskTotalBytes > 0 else { return 0 }
        let used = stats.diskTotalBytes > stats.diskFreeBytes
            ? stats.diskTotalBytes - stats.diskFreeBytes
            : 0
        return min(Double(used) / Double(stats.diskTotalBytes), 1)
    }
}

// MARK: - Bluetooth device chip

private struct DeviceChip: View {
    let device: BluetoothService.Device

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: device.kind.symbol)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))

            Text(device.name)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)

            ForEach(device.readings) { reading in
                HStack(spacing: 2) {
                    if !reading.label.isEmpty {
                        Text(reading.label)
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                    Text("\(reading.percent)%")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint(for: reading.percent))
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.06)))
    }

    private func tint(for percent: Int) -> Color {
        if percent <= 10 { return .red }
        if percent <= 20 { return .orange }
        return .white.opacity(0.85)
    }
}
