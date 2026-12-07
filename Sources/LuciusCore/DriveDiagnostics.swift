import Foundation
import CoreFoundation
import CryptoKit

enum DriveDiagnostics {
    static let title = "Startup drive health"

    static func startupDrives() async throws -> [DiagnosticFinding] {
        guard let startup = try await diskInfo("/") else {
            return [unavailable("Could not identify a physical drive behind the startup volume.")]
        }
        let disks = physicalDisks(for: startup)
        guard !disks.isEmpty else { return [unavailable("Could not identify a physical drive behind the startup volume.")] }
        let partitions = (startup["APFSPhysicalStores"] as? [[String: Any]] ?? []).compactMap { $0["APFSPhysicalStore"] as? String }
        return try await inspect(disks: disks.map { disk in
            (disk, partitions.first { wholeDisk($0) == disk } ?? startup["DeviceIdentifier"] as? String)
        }, startup: true)
    }

    static func connectedDrives() async throws -> [DiagnosticFinding] {
        let command = try await DiagnosticCommand.run("/usr/sbin/diskutil", ["list", "-plist", "physical"], seconds: 3)
        guard command.succeeded,
              let root = try? PropertyListSerialization.propertyList(from: command.output, format: nil) as? [String: Any],
              let devices = root["AllDisksAndPartitions"] as? [[String: Any]] else {
            return [unavailable("macOS did not return a list of connected physical drives.", title: "Connected drives")]
        }
        let disks: [(String, String?)] = devices.compactMap { device in
            guard let disk = device["DeviceIdentifier"] as? String, wholeDisk(disk) == disk else { return nil }
            let partitions = (device["Partitions"] as? [[String: Any]] ?? [])
            let likelyData = partitions.first { $0["Content"] as? String == "Apple_APFS" }
                ?? partitions.first { $0["Content"] as? String != "EFI" }
            return (disk, likelyData?["DeviceIdentifier"] as? String)
        }
        guard !disks.isEmpty else { return [unavailable("macOS did not list any physical drives.", title: "Connected drives")] }
        return try await inspect(disks: disks, startup: false)
    }

    private static func inspect(disks: [(String, String?)], startup: Bool) async throws -> [DiagnosticFinding] {
        let limit = startup ? 4 : 6
        var findings: [DiagnosticFinding] = []
        for (disk, partition) in disks.prefix(limit) {
            try Task.checkCancellation()
            let label = startup && disks.count == 1 ? title : "\(startup ? title : "Drive health") · \(disk)"
            guard let info = try await diskInfo(disk),
                  info["WholeDisk"] as? Bool == true,
                  info["DeviceIdentifier"] as? String == disk,
                  info["VirtualOrPhysical"] as? String != "Virtual" else {
                findings.append(unavailable("macOS did not confirm a whole physical drive.", title: label))
                continue
            }
            var key = localKey(info["DiskUUID"] as? String, disk: info)
            if key == nil, let partition, partition != disk, wholeDisk(partition) == disk,
               let slice = try await diskInfo(partition), slice["DeviceIdentifier"] as? String == partition {
                key = localKey(slice["DiskUUID"] as? String, disk: info)
            }
            findings.append(finding(for: info, title: label, localKey: key))
        }
        if disks.count > limit {
            let label = startup ? title : "Connected drives"
            findings.append(unavailable("Only the first \(limit) devices were checked.", title: label + " · remaining devices"))
        }
        return findings
    }

    private static func localKey(_ identity: String?, disk: [String: Any]) -> String? {
        guard let identity, let uuid = UUID(uuidString: identity), let model = disk["MediaName"] as? String,
              let size = disk["TotalSize"] as? NSNumber, size.int64Value > 0 else { return nil }
        // Stored locally and omitted from exports. BSD names are assigned dynamically.
        let bytes = Data("\(uuid.uuidString)|\(model)|\(size.stringValue)".utf8)
        return SHA256.hash(data: bytes).description
    }

    static func diskInfo(_ disk: String) async throws -> [String: Any]? {
        do {
            let command = try await DiagnosticCommand.run("/usr/sbin/diskutil", ["info", "-plist", disk], seconds: 2)
            guard command.succeeded else { return nil }
            return try PropertyListSerialization.propertyList(from: command.output, format: nil) as? [String: Any]
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    static func physicalDisks(for startup: [String: Any]) -> [String] {
        let identifiers: [String]
        if let stores = startup["APFSPhysicalStores"] as? [[String: Any]], !stores.isEmpty {
            identifiers = stores.compactMap { $0["APFSPhysicalStore"] as? String }
        } else {
            identifiers = [startup["ParentWholeDisk"] as? String ?? startup["DeviceIdentifier"] as? String].compactMap { $0 }
        }
        return Set(identifiers.compactMap(wholeDisk)).sorted()
    }

    private static func wholeDisk(_ identifier: String) -> String? {
        guard identifier.range(of: #"^disk[0-9]+(?:s[0-9]+)*$"#, options: .regularExpression) != nil,
              let whole = identifier.range(of: #"^disk[0-9]+"#, options: .regularExpression) else { return nil }
        return String(identifier[whole])
    }

    static func finding(for info: [String: Any], title: String = Self.title, localKey: String? = nil) -> DiagnosticFinding {
        let smartStatus = info["SMARTStatus"] as? String
        let log = info["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] ?? [:]
        let wear = integer("PERCENTAGE_USED", in: log, range: 0...255)
        let spare = integer("AVAILABLE_SPARE", in: log, range: 0...100)
        let threshold = integer("AVAILABLE_SPARE_THRESHOLD", in: log, range: 0...100)
        let errors = counter("MEDIA_ERRORS", in: log)
        // Ignore missing, zero and implausible composite temperatures.
        let celsius = integer("TEMPERATURE", in: log, range: 173...473).map { $0 - 273 }
        let hours = counter("POWER_ON_HOURS", in: log)
        let measurements: [DiagnosticMeasurement] = [
            wear.map { .init(.enduranceUsed, $0) }, spare.map { .init(.spareCapacity, $0) },
            threshold.map { .init(.spareThreshold, $0) }, errors.map { .init(.mediaErrors, $0) },
            celsius.map { .init(.driveTemperature, $0) }, hours.map { .init(.drivePowerOnHours, $0) }
        ].compactMap { $0 }
        let reasons = [
            wear.map { $0 >= 100 } == true ? "The drive has reached its estimated endurance." : nil,
            spare.flatMap { spare in threshold.map { spare < $0 } } == true ? "Spare capacity is below the drive’s threshold." : nil,
            errors.map { $0 > 0 } == true ? "The drive recorded unrecoverable media errors." : nil
        ].compactMap { $0 }
        let failed = smartStatus == "Failing" || smartStatus == "Failed"
        let status: DiagnosticStatus
        switch smartStatus {
        case _ where failed || !reasons.isEmpty: status = .attention
        case "Verified": status = .observed
        default: status = .unavailable
        }
        let value = switch (smartStatus, status) {
        case ("Verified", .attention): "SMART verified · counters to review"
        case ("Verified", _): "SMART verified"
        case (_, _) where failed: "SMART reports a failure"
        case (_, .attention): "Drive counters to review"
        default: "SMART status unavailable"
        }
        let model = (info["MediaName"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        var notes = reasons
        if let model { notes.append("Drive model: \(model).") }
        if let internalDrive = info["Internal"] as? Bool {
            notes.append(internalDrive ? "Connected internally." : "Connected externally.")
        }
        if measurements.isEmpty { notes.append("This drive did not expose supported health counters to macOS.") }
        notes.append("Lucius reads drive-reported SMART data. Drive self-tests and filesystem checks are separate.")
        return .init(.storage, title, status, value, notes.joined(separator: " "),
                     measurements: measurements.isEmpty ? nil : measurements, localDriveKey: localKey)
    }

    private static func unavailable(_ reason: String, title: String = Self.title) -> DiagnosticFinding {
        .init(.storage, title, .unavailable, "Drive health unavailable", reason)
    }

    private static func counter(_ key: String, in values: [String: Any]) -> Int64? {
        guard integer(key + "_1", in: values, range: 0...Int64.max) == 0 else { return nil }
        return integer(key + "_0", in: values, range: 0...Int64.max)
    }

    private static func integer(_ key: String, in values: [String: Any], range: ClosedRange<Int64>) -> Int64? {
        guard let number = values[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int64(number.stringValue), range.contains(value) else { return nil }
        return value
    }
}
