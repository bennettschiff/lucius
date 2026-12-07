import Foundation

public struct DiagnosticMeasurement: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case wiredMemory, compressedMemory, swapUsed, swapIn, swapOut
        case spaceAvailable, spaceTotal, activeInterfaces
        case enduranceUsed, spareCapacity, spareThreshold, mediaErrors, driveTemperature, drivePowerOnHours

        public var label: String {
            switch self {
            case .wiredMemory: "Wired RAM"
            case .compressedMemory: "Compressed RAM"
            case .swapUsed: "Swap in use"
            case .swapIn: "Moved from swap to RAM"
            case .swapOut: "Moved from RAM to swap"
            case .spaceAvailable: "Available space"
            case .spaceTotal: "Total space"
            case .activeInterfaces: "Addressed interfaces"
            case .enduranceUsed: "Rated endurance used"
            case .spareCapacity: "Drive spare capacity"
            case .spareThreshold: "Drive spare threshold"
            case .mediaErrors: "Unrecoverable media errors"
            case .driveTemperature: "Drive temperature"
            case .drivePowerOnHours: "Drive power-on hours"
            }
        }

        public var meaning: String {
            switch self {
            case .wiredMemory: "Memory that must stay in RAM."
            case .compressedMemory: "RAM occupied by compressed data."
            case .swapUsed: "Startup-disk space currently used to support RAM."
            case .swapIn: "Data retrieved from swap during the sample."
            case .swapOut: "Data written to swap during the sample."
            case .spaceAvailable: "Space macOS reports available on this volume."
            case .spaceTotal: "Capacity macOS reports for this volume."
            case .activeInterfaces: "Unique up, non-loopback interfaces with an IP address. Includes virtual interfaces."
            case .enduranceUsed: "Vendor wear estimate. At 100%, the drive has reached its estimated endurance."
            case .spareCapacity: "Reserve reported by the drive. Below its own spare threshold warrants review."
            case .spareThreshold: "Vendor’s minimum spare-capacity reference."
            case .mediaErrors: "Lifetime drive-reported count. Zero means none recorded. A nonzero count is worth reviewing."
            case .driveTemperature: "Controller-reported composite temperature. A safe limit depends on the drive."
            case .drivePowerOnHours: "Lifetime operating time reported by the drive. There is no universal maximum."
            }
        }
    }

    public let kind: Kind
    public let amount: Int64
    public var id: Kind { kind }
    public var formatted: String {
        switch kind {
        case .activeInterfaces, .mediaErrors: amount.formatted()
        case .enduranceUsed where amount == 255: "≥" + (Double(amount) / 100).formatted(.percent)
        case .enduranceUsed, .spareCapacity, .spareThreshold: (Double(amount) / 100).formatted(.percent)
        case .driveTemperature: amount.formatted() + " °C"
        case .drivePowerOnHours: amount.formatted() + " h"
        default: byteLabel(amount)
        }
    }
    init(_ kind: Kind, _ amount: Int64) { self.kind = kind; self.amount = amount }
}

public extension DiagnosticFinding {
    var storageHeadroom: String? {
        guard category == .storage, availableStorageFraction != nil,
              let available = measurements?.first(where: { $0.kind == .spaceAvailable })?.amount,
              let total = measurements?.first(where: { $0.kind == .spaceTotal })?.amount,
              total > 0, total >= available, available >= 0 else { return nil }
        let cutoff = Int64((Double(total) * DiagnosticRules.lowStorageThreshold).rounded(.up))
        if available == cutoff { return "At Lucius’s review threshold." }
        let difference = byteLabel(abs(available - cutoff))
        return available > cutoff
            ? "\(difference) above Lucius’s review threshold."
            : "Free up at least \(difference) to reach Lucius’s review threshold."
    }

}

public struct DiagnosticComparison: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let previous: String
    public let current: String
}

public extension DiagnosticReport {
    func comparison(to earlier: DiagnosticReport) -> [DiagnosticComparison] {
        guard completed, earlier.completed, earlier.completedAt <= startedAt else { return [] }
        return Self.compare(findings, to: earlier.findings)
    }

    static func compare(_ current: [DiagnosticFinding], to previous: [DiagnosticFinding]) -> [DiagnosticComparison] {
        let rows: [(DiagnosticCategory, String, String)] = [
            (.resources, "Memory pressure", "Memory pressure"),
            (.resources, "Swap in use", "Swap in use"),
            (.resources, "Thermal state", "Thermal state"),
            (.storage, "Startup volume", "Startup space free"),
            (.power, "Battery condition", "Battery condition")
        ]
        return rows.compactMap { category, findingTitle, title in
            guard let new = current.first(where: { $0.category == category && $0.title == findingTitle && $0.status != .unavailable }),
                  let old = previous.first(where: { $0.category == category && $0.title == findingTitle && $0.status != .unavailable }) else { return nil }
            if category == .storage {
                guard let currentPercent = new.storagePercentage, let previousPercent = old.storagePercentage else { return nil }
                return .init(id: findingTitle, title: title, previous: previousPercent, current: currentPercent)
            }
            return .init(id: findingTitle, title: title, previous: old.value, current: new.value)
        }
    }
}
