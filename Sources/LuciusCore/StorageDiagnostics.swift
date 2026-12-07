import Foundation

public enum StorageDiagnostics {
    public static let filesystemTitle = "Startup filesystem verification"
    static let selectedFilesystemTitle = "Selected volume filesystem"
    static let partitionTitle = "Selected volume partition map"

    public static func verifySelectedVolume(_ selection: URL) async throws -> [DiagnosticFinding] {
        let keys: Set<URLResourceKey> = [.volumeURLKey, .volumeIsLocalKey]
        guard let attributes = try? selection.resourceValues(forKeys: keys), attributes.volumeIsLocal == true,
              let volume = attributes.allValues[.volumeURLKey] as? URL else {
            return [.init(.storage, selectedFilesystemTitle, .unavailable, "Volume unavailable", "Select a folder on a locally mounted volume.")]
        }
        let path = volume.standardizedFileURL.path
        let fileSystem = try await verify(arguments: ["verifyVolume", path], title: selectedFilesystemTitle)
        guard let info = try await DriveDiagnostics.diskInfo(path) else { return [fileSystem] }
        let disks = DriveDiagnostics.physicalDisks(for: info)
        guard disks.count == 1, let disk = disks.first,
              let whole = try await DriveDiagnostics.diskInfo(disk),
              whole["WholeDisk"] as? Bool == true,
              whole["VirtualOrPhysical"] as? String != "Virtual" else {
            return [fileSystem, .init(.storage, partitionTitle, .unavailable, "Whole disk unavailable",
                                      "A single physical whole disk could not be identified from this volume.")]
        }
        return [fileSystem, try await verify(arguments: ["verifyDisk", disk], title: partitionTitle)]
    }

    public static func connectedDriveHealth() async throws -> [DiagnosticFinding] {
        try await DriveDiagnostics.connectedDrives()
    }

    public static func verifyStartupFilesystem() async throws -> DiagnosticFinding {
        try await verify(arguments: ["verifyVolume", "/"], title: filesystemTitle)
    }

    private static func verify(arguments: [String], title: String) async throws -> DiagnosticFinding {
        do {
            let result = try await DiagnosticCommand.run("/usr/sbin/diskutil", arguments, seconds: 30, outputLimit: 131_072)
            return verificationFinding(result, title: title)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .init(.storage, title, .unavailable, "Could not start verification",
                         "macOS could not start the verification utility. Use Disk Utility if the problem persists.")
        }
    }

    static func verificationFinding(_ result: DiagnosticCommandResult, title: String = Self.filesystemTitle) -> DiagnosticFinding {
        let output = result.text.lowercased()
        let partition = title == partitionTitle
        let subject = partition ? "Partition map" : "Filesystem"
        let corrupt = output.contains("was found to be corrupt") || output.contains("needs to be repaired")
            || output.contains("problems were found with the partition map")
        let status: DiagnosticStatus
        let value: String
        let detail: String
        if result.interrupted {
            status = .unavailable; value = "Verification did not finish"
            detail = "The verification reached the time or output limit. Apple’s Disk Utility can run a longer check."
        } else if corrupt {
            status = .attention; value = "\(subject) issue reported"
            detail = "macOS reported a structural issue. This run was verification only."
        } else if result.succeeded {
            status = .observed; value = "\(subject) verification completed"
            detail = "macOS reported successful verification."
        } else {
            status = .unavailable; value = "\(subject) could not be verified"
            detail = "macOS did not return a verdict. A volume can require a check from macOS Recovery."
        }
        let log = String(result.text.split(separator: "\n").suffix(12).joined(separator: "\n").suffix(1_800))
        return .init(.storage, title, status, value, log.isEmpty ? detail : detail + "\n\n" + log)
    }
}
