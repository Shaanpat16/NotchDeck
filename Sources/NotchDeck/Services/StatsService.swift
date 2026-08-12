import Foundation
import Darwin
import Combine

/// CPU, memory, network and disk sampling straight from Mach/BSD.
/// Everything here is permission-free.
final class StatsService: ObservableObject {

    /// 0…1
    @Published private(set) var cpuUsage: Double = 0
    /// 0…1
    @Published private(set) var memoryUsage: Double = 0
    @Published private(set) var memoryUsedBytes: UInt64 = 0
    @Published private(set) var memoryTotalBytes: UInt64 = 0
    @Published private(set) var downloadBytesPerSecond: Double = 0
    @Published private(set) var uploadBytesPerSecond: Double = 0
    @Published private(set) var diskFreeBytes: UInt64 = 0
    @Published private(set) var diskTotalBytes: UInt64 = 0
    /// Rolling window of recent CPU samples, for the sparkline.
    @Published private(set) var cpuHistory: [Double] = Array(repeating: 0, count: 40)

    private var timer: Timer?
    private var previousCPUTicks: (busy: UInt64, total: UInt64)?
    private var previousNetwork: (received: UInt64, sent: UInt64, timestamp: CFAbsoluteTime)?

    func start() {
        // Started and stopped as you switch tabs, so it must be idempotent.
        guard timer == nil else { return }
        memoryTotalBytes = ProcessInfo.processInfo.physicalMemory
        sampleDisk()
        sample()

        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.sample()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private var diskSampleCounter = 0

    private func sample() {
        sampleCPU()
        sampleMemory()
        sampleNetwork()

        diskSampleCounter += 1
        if diskSampleCounter % 20 == 0 { sampleDisk() }
    }

    // MARK: - CPU

    private func sampleCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, reboundPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        // cpu_ticks order: USER, SYSTEM, IDLE, NICE
        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)

        let busy = user &+ system &+ nice
        let total = busy &+ idle

        defer { previousCPUTicks = (busy, total) }
        guard let previous = previousCPUTicks else { return }

        let busyDelta = Double(busy &- previous.busy)
        let totalDelta = Double(total &- previous.total)
        guard totalDelta > 0 else { return }

        let usage = min(max(busyDelta / totalDelta, 0), 1)
        cpuUsage = usage

        var history = cpuHistory
        history.removeFirst()
        history.append(usage)
        cpuHistory = history
    }

    // MARK: - Memory

    private func sampleMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)

        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, reboundPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let pageSize = UInt64(vm_kernel_page_size)
        // Matches roughly what Activity Monitor calls "Memory Used".
        let used = (UInt64(stats.active_count)
                    + UInt64(stats.wire_count)
                    + UInt64(stats.compressor_page_count)) * pageSize

        memoryUsedBytes = used
        let total = memoryTotalBytes
        memoryUsage = total > 0 ? min(Double(used) / Double(total), 1) : 0
    }

    // MARK: - Network

    private func sampleNetwork() {
        var received: UInt64 = 0
        var sent: UInt64 = 0

        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0 else { return }
        defer { freeifaddrs(addresses) }

        var cursor = addresses
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }

            guard let address = current.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_LINK) else { continue }

            let name = String(cString: current.pointee.ifa_name)
            // Skip loopback and virtual bridges so the numbers reflect real traffic.
            if name.hasPrefix("lo") || name.hasPrefix("bridge") || name.hasPrefix("utun") { continue }

            guard let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) else { continue }
            received &+= UInt64(data.pointee.ifi_ibytes)
            sent &+= UInt64(data.pointee.ifi_obytes)
        }

        let now = CFAbsoluteTimeGetCurrent()
        defer { previousNetwork = (received, sent, now) }
        guard let previous = previousNetwork else { return }

        let interval = now - previous.timestamp
        guard interval > 0.1 else { return }

        // Counters can reset when an interface cycles; clamp instead of going negative.
        let downDelta = received >= previous.received ? received - previous.received : 0
        let upDelta = sent >= previous.sent ? sent - previous.sent : 0

        downloadBytesPerSecond = Double(downDelta) / interval
        uploadBytesPerSecond = Double(upDelta) / interval
    }

    // MARK: - Disk

    private func sampleDisk() {
        let url = URL(fileURLWithPath: "/")
        guard let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeTotalCapacityKey
        ]) else { return }

        if let total = values.volumeTotalCapacity {
            diskTotalBytes = UInt64(max(total, 0))
        }
        if let available = values.volumeAvailableCapacityForImportantUsage {
            diskFreeBytes = UInt64(max(available, 0))
        }
    }
}

// MARK: - Formatting helpers

enum ByteFormat {
    /// One shared formatter: these strings are rebuilt on every stats redraw,
    /// and allocating a `ByteCountFormatter` each time is pure waste.
    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useGB, .useMB, .useKB]
        formatter.countStyle = .memory
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    static func size(_ bytes: UInt64) -> String {
        formatter.string(fromByteCount: Int64(bytes))
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        let value = max(bytesPerSecond, 0)
        if value < 1_000 { return "0 KB/s" }
        if value < 1_000_000 { return String(format: "%.0f KB/s", value / 1_000) }
        return String(format: "%.1f MB/s", value / 1_000_000)
    }
}
