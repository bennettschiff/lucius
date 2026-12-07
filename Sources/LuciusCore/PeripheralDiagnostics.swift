import Foundation

public enum PeripheralDiagnostics {
    static let title = "USB and Thunderbolt topology"

    public static func inspect() async throws -> DiagnosticFinding {
        let result = try await DiagnosticCommand.run("/usr/sbin/system_profiler",
                                                     ["SPUSBDataType", "SPThunderboltDataType", "-json", "-detailLevel", "mini"],
                                                     seconds: 7, outputLimit: 524_288)
        guard result.succeeded,
              let root = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any],
              !root.isEmpty else {
            return .init(.hardware, title, .unavailable, "Topology unavailable",
                         "macOS did not return hardware profiler sections within the time and output limits.")
        }
        let usb = root["SPUSBDataType"] as? [[String: Any]]
        let thunderbolt = root["SPThunderboltDataType"] as? [[String: Any]]
        guard usb != nil || thunderbolt != nil else {
            return .init(.hardware, title, .unavailable, "Topology unavailable", "macOS returned no supported device sections.")
        }
        let rows = topology(usb: usb ?? [], thunderbolt: thunderbolt ?? [])
        let missing = [usb == nil ? "USB" : nil, thunderbolt == nil ? "Thunderbolt" : nil].compactMap { $0 }
        let coverage = missing.isEmpty ? "" : "\nUnavailable sections: " + missing.joined(separator: ", ") + "."
        return .init(.hardware, title, .information, "\(rows.count) reported topology entries",
                     (rows.isEmpty ? "No entries were returned." : rows.joined(separator: "\n"))
                     + coverage + "\n\nThe speed fields are macOS-reported link information. They may be device capabilities and do not measure actual throughput.")
    }

    static func topology(usb: [[String: Any]], thunderbolt: [[String: Any]]) -> [String] {
        var rows: [String] = []
        func add(_ nodes: [[String: Any]], prefix: String, depth: Int) {
            guard depth < 8 else { return }
            for node in nodes.prefix(40) where rows.count < 80 {
                let name = String((node["_name"] as? String ?? "Unnamed device").prefix(96))
                let path = prefix.isEmpty ? name : prefix + " → " + name
                let speed = ["device_speed", "link_speed", "receptacle_speed", "current_link_speed"]
                    .compactMap { node[$0] as? String }.first
                    .map { " · " + String($0.prefix(64)).replacingOccurrences(of: "up_to_", with: "up to ").replacingOccurrences(of: "_", with: " ") } ?? ""
                rows.append(path + speed)
                if let children = node["_items"] as? [[String: Any]] { add(children, prefix: path, depth: depth + 1) }
            }
        }
        add(usb, prefix: "USB", depth: 0)
        add(thunderbolt, prefix: "Thunderbolt", depth: 0)
        return rows
    }
}
