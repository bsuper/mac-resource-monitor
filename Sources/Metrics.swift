import Darwin
import Dispatch
import Foundation

enum LoadLevel: Int, Comparable, Sendable {
    case normal, elevated, critical

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct MemoryReading: Sendable {
    let used: UInt64
    let total: UInt64
    let swap: UInt64?

    var fraction: Double { Double(used) / Double(total) }
}

struct StorageReading: Sendable {
    let available: UInt64
    let total: UInt64

    var usedFraction: Double { 1 - Double(available) / Double(total) }

    var level: LoadLevel {
        if available < 5_000_000_000 { return .critical }
        if available < 15_000_000_000 { return .elevated }
        return .normal
    }
}

struct NetworkReading: Sendable {
    let download: Double
    let upload: Double
}

struct ResourceSnapshot: Sendable {
    var time: Date?
    var cpu: Double?
    var cpuHistory: [Double] = []
    var memory: MemoryReading?
    var pressure: LoadLevel?
    var storage: StorageReading?
    var network: NetworkReading?
    var thermal: ProcessInfo.ThermalState?

    var cpuLevel: LoadLevel? {
        guard cpu != nil, cpuHistory.count >= 5 else { return nil }
        let average = cpuHistory.suffix(5).reduce(0, +) / 5
        if average >= 0.95 { return .critical }
        if average >= 0.80 { return .elevated }
        return .normal
    }

    var thermalLevel: LoadLevel? {
        guard let thermal else { return nil }
        switch thermal {
        case .nominal, .fair: return .normal
        case .serious: return .elevated
        case .critical: return .critical
        @unknown default: return nil
        }
    }

    var indicators: [(label: String, level: LoadLevel?)] {
        [("CPU load", cpuLevel), ("Memory pressure", pressure),
         ("Low disk space", storage?.level), ("Thermal stress", thermalLevel)]
    }

    var level: LoadLevel? {
        let levels = indicators.compactMap(\.level)
        if let highest = levels.max(), highest > .normal { return highest }
        return levels.count == indicators.count ? .normal : nil
    }
}

// Sampling and pressure notifications are confined to one serial queue.
final class SystemSampler: @unchecked Sendable {
    private struct CPUCounters {
        let user: UInt32
        let system: UInt32
        let nice: UInt32
        let idle: UInt32

        func utilization(since earlier: Self) -> Double? {
            let busy = UInt64(user &- earlier.user) + UInt64(system &- earlier.system)
                + UInt64(nice &- earlier.nice)
            let total = busy + UInt64(idle &- earlier.idle)
            return total > 0 ? Double(busy) / Double(total) : nil
        }
    }

    private struct NetworkCounters {
        let received: UInt64
        let sent: UInt64
    }

    private let host = mach_host_self()
    private lazy var pageSize: UInt64? = {
        var size: vm_size_t = 0
        return host_page_size(host, &size) == KERN_SUCCESS && size > 0 ? UInt64(size) : nil
    }()
    private var previousCPU: CPUCounters?
    private var previousNetwork: [UInt16: NetworkCounters]?
    private var previousTime: UInt64?
    private var history: [Double] = []
    private var cachedStorage: StorageReading?
    private var storageReadTime: UInt64?
    private var lastPressureEvent: LoadLevel?
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    deinit { mach_port_deallocate(mach_task_self_, host) }

    // Both the timer and pressure callbacks run on the sampling queue.
    func observePressure(on queue: DispatchQueue) {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: queue)
        source.setEventHandler { @Sendable [weak self] in
            guard let self, let flags = pressureSource?.data else { return }
            if flags.contains(.critical) {
                lastPressureEvent = .critical
            } else if flags.contains(.warning) {
                lastPressureEvent = .elevated
            } else if flags.contains(.normal) {
                lastPressureEvent = .normal
            }
        }
        pressureSource = source
        source.resume()
    }

    func sample() -> ResourceSnapshot {
        let now = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        let elapsed = previousTime.map { Double(now - $0) / 1_000_000_000 }
        let continuous = elapsed.map { $0 > 0 && $0 < 4 } ?? false
        let counters = cpuCounters()
        let cpu = continuous ? counters.flatMap { current in
            previousCPU.flatMap { current.utilization(since: $0) }
        } : nil
        if let cpu {
            history.append(cpu)
            if history.count > 30 { history.removeFirst() }
        } else {
            history.removeAll(keepingCapacity: true)
        }
        previousCPU = counters
        previousTime = now

        let interfaces = networkCounters()
        var network: NetworkReading?
        if continuous, let elapsed, let interfaces, let previousNetwork {
            var received: Double = 0
            var sent: Double = 0
            for (index, current) in interfaces {
                guard let previous = previousNetwork[index],
                      current.received >= previous.received, current.sent >= previous.sent else { continue }
                received += Double(current.received - previous.received)
                sent += Double(current.sent - previous.sent)
            }
            network = NetworkReading(download: received / elapsed, upload: sent / elapsed)
        }
        previousNetwork = interfaces

        // Capacity changes slowly. Avoid doing a filesystem query on every tick.
        if storageReadTime.map({ now - $0 >= 10_000_000_000 }) ?? true {
            cachedStorage = storageReading()
            storageReadTime = now
        }

        return ResourceSnapshot(time: Date(), cpu: cpu, cpuHistory: history,
                                memory: memoryReading(), pressure: memoryPressure(),
                                storage: cachedStorage, network: network,
                                thermal: ProcessInfo.processInfo.thermalState)
    }

    private func cpuCounters() -> CPUCounters? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        return CPUCounters(user: user, system: system, nice: nice, idle: idle)
    }

    private func memoryReading() -> MemoryReading? {
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let total = ProcessInfo.processInfo.physicalMemory
        guard total > 0, let pageSize else { return nil }
        let appPages = max(0, Int64(info.internal_page_count) - Int64(info.purgeable_count))
        let usedPages = UInt64(appPages) + UInt64(info.wire_count) + UInt64(info.compressor_page_count)
        let used = min(total, usedPages * pageSize)

        var swap = xsw_usage()
        var size = MemoryLayout.size(ofValue: swap)
        let swapResult = sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        return MemoryReading(used: used, total: total, swap: swapResult == 0 ? swap.xsu_used : nil)
    }

    private func memoryPressure() -> LoadLevel? {
        // XNU exposes dispatch flags here, distinct from its internal pressure enum.
        var value: UInt32 = 0
        var size = MemoryLayout.size(ofValue: value)
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &value, &size, nil, 0) == 0
        else { return lastPressureEvent }
        switch value {
        case UInt32(DispatchSource.MemoryPressureEvent.normal.rawValue): return .normal
        case UInt32(DispatchSource.MemoryPressureEvent.warning.rawValue): return .elevated
        case UInt32(DispatchSource.MemoryPressureEvent.critical.rawValue): return .critical
        default: return lastPressureEvent
        }
    }

    private func storageReading() -> StorageReading? {
        var statistics = statfs()
        if statfs("/System/Volumes/Data", &statistics) != 0 && statfs("/", &statistics) != 0 {
            return nil
        }
        let blockSize = UInt64(statistics.f_bsize)
        let total = statistics.f_blocks * blockSize
        guard total > 0 else { return nil }
        let available = min(total, statistics.f_bavail * blockSize)
        return StorageReading(available: available, total: total)
    }

    private func networkCounters() -> [UInt16: NetworkCounters]? {
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        let result = buffer.withUnsafeMutableBytes { bytes in
            sysctl(&mib, u_int(mib.count), bytes.baseAddress, &size, nil, 0)
        }
        guard result == 0, size <= buffer.count else { return nil }
        return buffer.withUnsafeBytes { bytes in
            var interfaces: [UInt16: NetworkCounters] = [:]
            var offset = 0
            while size - offset >= 4 {
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { break }
                let version = bytes[offset + 2]
                let type = bytes[offset + 3]
                if version == RTM_VERSION, type == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size {
                    let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    let data = header.ifm_data
                    // macOS represents both Ethernet and Wi-Fi as Ethernet at this layer.
                    if data.ifi_type == IFT_ETHER, header.ifm_flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING) {
                        interfaces[header.ifm_index] = NetworkCounters(received: data.ifi_ibytes, sent: data.ifi_obytes)
                    }
                }
                offset += length
            }
            return interfaces
        }
    }
}
