import Foundation
import Network

public enum ConnectionDiagnostics {
    private struct Reading: Sendable {
        let status: DiagnosticStatus
        let value: String
    }

    public static func path() async throws -> DiagnosticFinding {
        let monitor = NWPathMonitor()
        let readings = AsyncStream<Reading>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            monitor.pathUpdateHandler = { path in
                let details: Reading
                switch path.status {
                case .satisfied:
                    let types: [(NWInterface.InterfaceType, String)] = [(.wifi, "Wi-Fi"), (.wiredEthernet, "Ethernet"), (.cellular, "Cellular"), (.other, "Other")]
                    let active = types.filter { path.usesInterfaceType($0.0) }.map(\.1)
                    let via = active.isEmpty ? "" : " via " + active.joined(separator: ", ")
                    details = .init(status: .observed, value: "Usable path" + via)
                case .unsatisfied:
                    details = .init(status: .attention, value: "No usable network path")
                case .requiresConnection:
                    details = .init(status: .information, value: "A connection needs to be established")
                @unknown default:
                    details = .init(status: .unavailable, value: "Unrecognized path status")
                }
                continuation.yield(details)
                continuation.finish()
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "Lucius.connection-path"))
        }
        let result = await withTaskGroup(of: Reading?.self) { group in
            group.addTask {
                var iterator = readings.makeAsyncIterator()
                return await iterator.next()
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(2))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        monitor.cancel()
        try Task.checkCancellation()
        return .init(.network, "Network path", result?.status ?? .unavailable,
                     result?.value ?? "No path reading within 2 seconds",
                     "This is macOS’s local routing assessment. Lucius sent no requests to verify DNS, Wi-Fi signal, or internet access.")
    }
}
