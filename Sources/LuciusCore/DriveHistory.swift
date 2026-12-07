import Foundation

public struct DriveHistoryEntry: Identifiable, Sendable {
    public let date: Date
    public let endurance: String?
    public let spare: String?
    public let mediaErrors: String?
    public var id: Date { date }
}

public extension DiagnosticReport {
    func driveHistory(for finding: DiagnosticFinding, earlierReports: [DiagnosticReport]) -> [DriveHistoryEntry] {
        guard completed, let key = finding.localDriveKey else { return [] }
        let earlier = earlierReports.filter { $0.completed && $0.completedAt <= startedAt && $0.startedAt < startedAt }
        return (earlier + [self]).sorted { $0.completedAt < $1.completedAt }.compactMap { report in
            let matches = report.findings.filter { $0.localDriveKey == key && $0.isDriveHealth }
            guard matches.count == 1, let measurements = matches.first?.measurements else { return nil }
            func reading(_ kind: DiagnosticMeasurement.Kind) -> String? {
                measurements.first(where: { $0.kind == kind })?.formatted
            }
            let endurance = reading(.enduranceUsed)
            let spare = reading(.spareCapacity)
            let errors = reading(.mediaErrors)
            if endurance == nil && spare == nil && errors == nil { return nil }
            return .init(date: report.completedAt, endurance: endurance, spare: spare, mediaErrors: errors)
        }
    }
}
