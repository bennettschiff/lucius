import Foundation

public enum GuidedCheckup: String, CaseIterable, Codable, Sendable, Identifiable {
    case slowdown, heat, battery, storage, connection
    public var id: Self { self }
    public var title: String {
        switch self {
        case .slowdown: "My Mac feels slow"
        case .heat: "My Mac feels hot"
        case .battery: "Battery drains quickly"
        case .storage: "I’m getting storage warnings"
        case .connection: "My connection keeps dropping"
        }
    }
    public var symbol: String {
        switch self {
        case .slowdown: "speedometer"
        case .heat: "thermometer.high"
        case .battery: "battery.25percent"
        case .storage: "internaldrive"
        case .connection: "wifi.exclamationmark"
        }
    }
    public var coverage: String {
        switch self {
        case .slowdown: "Memory pressure, swap activity, and startup storage."
        case .heat: "Thermal pressure and memory activity while the Mac feels hot."
        case .battery: "Current charge, battery wear, and thermal conditions."
        case .storage: "Available space and the startup drive’s SMART readings."
        case .connection: "Addressed interfaces and whether macOS has a usable network path."
        }
    }
    public var categories: [DiagnosticCategory] {
        switch self {
        case .slowdown: [.resources, .storage]
        case .heat: [.resources]
        case .battery: [.power, .resources]
        case .storage: [.storage]
        case .connection: [.network]
        }
    }

    public func nextStep(findings: [DiagnosticFinding]) -> String {
        let flagged = findings.filter { $0.status == .attention }
        if let drive = flagged.first(where: \.isDriveHealth), let next = drive.nextAction { return next }
        if let next = flagged.compactMap(\.nextAction).first { return next }
        if findings.isEmpty { return "Run this check again while the symptom is happening." }
        switch self {
        case .slowdown:
            return "Start a one-minute recording while your Mac is slowing down. Compare CPU activity, memory pressure, and swaps at the same time."
        case .heat:
            return "Start a one-minute recording while the Mac feels hot to see whether thermal pressure persists."
        case .battery:
            return "Open System Settings → Battery and review recent usage and screen-on time. Compare runtime after a full charge under similar conditions."
        case .storage:
            return "Open System Settings → General → Storage for a breakdown. If files are unreadable, run the separate filesystem verification."
        case .connection:
            return "While the issue is happening, try the affected site or app on another device using the same network. This helps tell whether the issue is local to this Mac."
        }
    }

    public var suggestsRecording: Bool { self == .slowdown || self == .heat }
}
