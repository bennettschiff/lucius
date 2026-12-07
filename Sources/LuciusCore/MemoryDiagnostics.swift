import Darwin
import Foundation

enum MemoryDiagnostics {
    struct Snapshot {
        let wired: Int64
        let compressed: Int64
        let swapIns: UInt64
        let swapOuts: UInt64
        let pageSize: UInt64

        func traffic(since earlier: Self) -> [DiagnosticMeasurement] {
            guard pageSize == earlier.pageSize, swapIns >= earlier.swapIns, swapOuts >= earlier.swapOuts,
                  let movedIn = Self.bytes(swapIns - earlier.swapIns, pageSize: pageSize),
                  let movedOut = Self.bytes(swapOuts - earlier.swapOuts, pageSize: pageSize) else { return [] }
            return [.init(.swapIn, movedIn), .init(.swapOut, movedOut)]
        }

        static func bytes(_ pages: UInt64, pageSize: UInt64) -> Int64? {
            let (amount, overflow) = pages.multipliedReportingOverflow(by: pageSize)
            return overflow ? nil : Int64(exactly: amount)
        }
    }

    static func snapshot() -> Snapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let expectedCount = count
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(expectedCount)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var hostPageSize: vm_size_t = 0
        let pageResult = host_page_size(host, &hostPageSize)
        let pageSize = UInt64(hostPageSize)
        // Require the fields we read, even when this SDK knows about a newer revision.
        let requiredBytes = (MemoryLayout<vm_statistics64>.offset(of: \.compressor_page_count) ?? MemoryLayout<vm_statistics64>.stride)
            + MemoryLayout<natural_t>.size
        guard result == KERN_SUCCESS, pageResult == KERN_SUCCESS, Int(count) * MemoryLayout<integer_t>.stride >= requiredBytes, pageSize > 0,
              let wired = Snapshot.bytes(UInt64(stats.wire_count), pageSize: pageSize),
              let compressed = Snapshot.bytes(UInt64(stats.compressor_page_count), pageSize: pageSize) else { return nil }
        return .init(wired: wired, compressed: compressed, swapIns: stats.swapins, swapOuts: stats.swapouts, pageSize: pageSize)
    }
}
