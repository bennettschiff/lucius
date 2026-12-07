import Darwin
import Foundation

public struct SystemRecordingSample: Codable, Sendable, Identifiable {
    public var id: Int { interval }
    public let interval: Int
    public let seconds: Double
    public let cpuPercent: Double?
    public let pressure: String?
    public let thermal: String
    public let compressedBytes: Int64?
    public let swapInBytesPerSecond: Double?
    public let swapOutBytesPerSecond: Double?
}

public struct SystemRecording: Codable, Sendable, Identifiable {
    public static let intervalCount = 60
    public let id: UUID
    public let startedAt: Date
    public let samples: [SystemRecordingSample]
    public let reachedEnd: Bool?
    public var completed: Bool { reachedEnd ?? (samples.count == Self.intervalCount) }

    public var peakCPU: Double? { samples.compactMap(\.cpuPercent).max() }
    public var highestPressure: String? {
        ["Normal", "Warning", "Critical"].last { level in samples.contains { $0.pressure == level } }
    }
    public var highestThermal: String? {
        ["Nominal", "Fair", "Serious", "Critical"].last { level in samples.contains { $0.thermal == level } }
    }
    public var elevatedPressureSamples: Int { samples.count { $0.pressure == "Warning" || $0.pressure == "Critical" } }
    public var pressureSamples: Int { samples.count { $0.pressure != nil } }

    public var csv: String {
        let rows = samples.map { sample in
            [String(sample.interval), String(sample.seconds), sample.cpuPercent.map { String($0) } ?? "",
             sample.pressure ?? "", sample.thermal, sample.compressedBytes.map { String($0) } ?? "",
             sample.swapInBytesPerSecond.map { String($0) } ?? "",
             sample.swapOutBytesPerSecond.map { String($0) } ?? ""].joined(separator: ",")
        }
        return (["interval,elapsed_seconds,cpu_percent,memory_pressure,thermal_state,compressed_bytes,swap_in_bytes_per_second,swap_out_bytes_per_second"]
                + rows).joined(separator: "\n") + "\n"
    }

    public static func record(onSample: @Sendable (SystemRecordingSample) async -> Void) async -> Self {
        let startedAt = Date()
        let clock = ContinuousClock()
        let start = clock.now
        let end = start.advanced(by: .seconds(intervalCount))
        var previousAt = start
        var previousCPU = cpuSnapshot()
        var previousMemory = MemoryDiagnostics.snapshot()
        var samples: [SystemRecordingSample] = []
        for interval in 1...intervalCount {
            do { try await clock.sleep(until: start.advanced(by: .seconds(interval))) }
            catch { break }
            let now = clock.now
            // A suspended Mac can miss intervals. Skip missed slots instead of catching up in a burst.
            let elapsed = seconds(from: start, to: now)
            let slot = min(intervalCount, Int(elapsed))
            guard !Task.isCancelled, now < end.advanced(by: .seconds(1)) else { break }
            guard slot >= interval, slot > (samples.last?.interval ?? 0) else { continue }

            let cpu = cpuSnapshot()
            let memory = MemoryDiagnostics.snapshot()
            let duration = seconds(from: previousAt, to: now)
            let traffic = previousMemory.flatMap { memory?.traffic(since: $0) } ?? []
            let pressure = DiagnosticRules.pressure(HardwareEngine.pressure())
            let sample = SystemRecordingSample(
                interval: slot, seconds: elapsed,
                cpuPercent: previousCPU.flatMap { earlier in cpu?.percent(since: earlier) },
                pressure: pressure.0 == .unavailable ? nil : pressure.1, thermal: HardwareEngine.thermal,
                compressedBytes: memory?.compressed,
                swapInBytesPerSecond: duration > 0 ? traffic.first(where: { $0.kind == .swapIn }).map { Double($0.amount) / duration } : nil,
                swapOutBytesPerSecond: duration > 0 ? traffic.first(where: { $0.kind == .swapOut }).map { Double($0.amount) / duration } : nil
            )
            samples.append(sample)
            await onSample(sample)
            previousCPU = cpu
            previousMemory = memory
            previousAt = now
        }
        return .init(id: UUID(), startedAt: startedAt, samples: samples,
                     reachedEnd: !Task.isCancelled && clock.now >= end)
    }

    private static func seconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) + Double(components.attoseconds) / 1e18
    }

    struct CPUTicks {
        let active: [UInt32]
        let idle: UInt32

        func percent(since older: Self) -> Double? {
            let activeDelta = zip(active, older.active).reduce(0.0) { $0 + Double($1.0 &- $1.1) }
            let totalDelta = activeDelta + Double(idle &- older.idle)
            return totalDelta > 0 ? 100 * activeDelta / totalDelta : nil
        }
    }

    private static func cpuSnapshot() -> CPUTicks? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let expected = count
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(expected)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count >= expected else { return nil }
        // CPU_STATE_USER, CPU_STATE_SYSTEM, CPU_STATE_IDLE, CPU_STATE_NICE.
        return .init(active: [load.cpu_ticks.0, load.cpu_ticks.1, load.cpu_ticks.3], idle: load.cpu_ticks.2)
    }
}
