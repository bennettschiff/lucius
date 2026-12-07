import Foundation

public struct DiagnosticReference: Sendable {
    public enum Tone: Sendable { case expected, monitor, review, critical }
    public struct Stage: Sendable {
        public let label: String
        public let tone: Tone
        public init(_ label: String, _ tone: Tone) { self.label = label; self.tone = tone }
    }

    public enum Scale: Sendable {
        case stages([Stage], current: Int?)
        case number(current: Double?, maximum: Double, cutoff: Double?, reviewBelow: Bool?, labels: [String])
    }

    public let title: String
    public let detail: String
    public let reading: String?
    public let scale: Scale?

    public init(_ title: String, _ detail: String, reading: String? = nil, scale: Scale? = nil) {
        self.title = title; self.detail = detail; self.reading = reading; self.scale = scale
    }

    var plainText: String {
        let stages: String
        if case let .stages(values, current) = scale {
            stages = " " + values.enumerated().map { index, stage in
                stage.label + (index == current ? " (measured)" : "")
            }.joined(separator: " → ") + "."
        } else {
            stages = ""
        }
        return title + (reading.map { " (\($0))" } ?? "") + ". " + detail + stages
    }

    static func thermal(current: String?, title: String = "macOS thermal scale") -> Self {
        let stages = [Stage("Nominal", .expected), Stage("Fair", .monitor), Stage("Serious", .review), Stage("Critical", .critical)]
        return .init(title, "Nominal is normal, Fair is slightly elevated, and Serious or Critical warrants review. macOS reports these as levels. Individual sensor temperatures do not define them.",
                     scale: .stages(stages, current: stages.firstIndex { $0.label == current }))
    }
}

public extension DiagnosticFinding {
    var references: [DiagnosticReference] {
        typealias Stage = DiagnosticReference.Stage
        switch (category, title) {
        case (.resources, "Memory pressure"):
            let stages = [Stage("Normal", .expected), Stage("Warning", .monitor), Stage("Critical", .critical)]
            return [.init("macOS memory pressure scale", "Normal means memory is serving demand. Warning means elevated demand. Critical means heavy strain. macOS combines several signals, including swap rate, to determine the level.",
                          scale: .stages(stages, current: stages.firstIndex { $0.label == value }))]
        case (.resources, "Thermal state"):
            return [.thermal(current: value)]
        case (.resources, "Installed memory"):
            return [.init("How to judge it", "There is no pass or fail in GB. Check whether memory pressure stays Normal while running your usual apps.")]
        case (.resources, "Swap in use"):
            return [.init("How to judge it", "There is no fixed GB cutoff. Sustained Warning or Critical memory pressure during slowdowns is a stronger signal than a single swap total.")]
        case (.resources, _):
            return [.init("How to judge it", "Compare the reported value under your usual workload, then check memory pressure and thermal state.")]
        case (.storage, _) where isStorageVerification:
            return [.init("What is verified", "macOS checks the selected structure. Verification does not repair it or measure drive wear.")]
        case (.storage, _) where isStorageWorkload:
            return [.init("How to judge it", "A complete read measures this sample only. A round trip compares the SHA-256 of all bytes written and read. There is no universal throughput cutoff.")]
        case (.storage, _) where isDriveHealth:
            var result: [DiagnosticReference] = [.init("What the drive reports", "Verified is the drive’s overall SMART status. A SMART failure or evidence of wear beyond the drive’s limits warrants review.")]
            let telemetry = measurements ?? []
            if let wear = telemetry.first(where: { $0.kind == .enduranceUsed }) {
                let maximum = max(100, Double(wear.amount))
                result.append(.init("Rated endurance used", "100% is the drive’s estimated endurance limit. Reaching it warrants review.",
                                    reading: wear.formatted, scale: .number(current: Double(wear.amount), maximum: maximum, cutoff: 100,
                                                                          reviewBelow: false, labels: ["0%", (maximum / 100).formatted(.percent)])))
            }
            if let spare = telemetry.first(where: { $0.kind == .spareCapacity }),
               let threshold = telemetry.first(where: { $0.kind == .spareThreshold }) {
                result.append(.init("Drive spare capacity", "Below \(threshold.formatted) → Review. The drive supplies this threshold.",
                                    reading: spare.formatted, scale: .number(current: Double(spare.amount), maximum: 100,
                                                                           cutoff: Double(threshold.amount), reviewBelow: true, labels: ["0%", "100%"])))
            }
            return result
        case (.storage, _):
            let cutoff = DiagnosticRules.lowStorageThreshold
            let threshold = cutoff.formatted(.percent)
            return [.init("Lucius free-space scale", "Below \(threshold) free → Review. \(threshold) or more → In range.",
                          reading: storagePercentage.map { "\($0) free" },
                          scale: .number(current: availableStorageFraction, maximum: 1, cutoff: cutoff, reviewBelow: true, labels: ["0%", "100%"]))]
        case (.power, "Battery condition"):
            let stages = [Stage("Normal", .expected), Stage("Service recommended", .review)]
            let current = switch status { case .observed: 0; case .attention: 1; default: nil as Int? }
            let capacity = reportedPercent(after: "Maximum capacity: ", in: explanation)
            let cycles = explanation.range(of: "Cycle count: ").flatMap { Int(explanation[$0.upperBound...].prefix(while: \.isNumber)) }
            let limit = batteryCycleLimit.flatMap { $0 > 0 ? $0 : nil }
            let limitText = limit.map { "Apple’s limit for this model is \($0.formatted()) cycles." }
                ?? "Apple’s limit depends on the model. See Apple’s cycle count table for your Mac."
            let cycleScale: DiagnosticReference.Scale? = limit.map { limit in
                .number(current: cycles.map(Double.init), maximum: Double(limit), cutoff: nil, reviewBelow: false,
                        labels: ["0", limit.formatted()])
            }
            return [
                .init("macOS battery condition", "macOS assigns the condition. Service recommended is the signal to review Battery Health.",
                      scale: .stages(stages, current: current)),
                .init("Maximum capacity", "100% is original capacity. Apple uses 80% at the model’s cycle limit as a design reference. macOS determines the service verdict.",
                      reading: capacity.map { $0.formatted(.percent) },
                      scale: .number(current: capacity, maximum: 1, cutoff: 0.8, reviewBelow: nil, labels: ["0%", "80%", "100%"])),
                .init("Charge cycles", limitText, reading: cycles.map { count in limit.map { "\(count.formatted()) / \($0.formatted())" } ?? count.formatted() }, scale: cycleScale)
            ]
        case (.power, _) where displayTitle == "Battery charge" || value.contains("% charged"):
            let charge = reportedPercent(after: "", in: value)
            return [.init("Current charge scale", "0% is empty and 100% is full. Where you are on this scale describes charge remaining, while battery condition describes wear.",
                          scale: .number(current: charge, maximum: 1, cutoff: nil, reviewBelow: false, labels: ["0%", "100%"]))]
        case (.power, _):
            return [.init("How to judge it", "A desktop Mac can run without a battery. A supported UPS or internal battery must be visible to macOS to provide a reading.")]
        case (.components, _):
            return [Scanner.cpuReference(sustained: sustainedComponentCPU)]
        case (.network, "Network path"):
            return [.init("What counts", "A usable path means macOS can route traffic. No usable path warrants checking Wi-Fi, Ethernet, or VPN settings.")]
        case (.network, _) where title != "Configured interfaces" && title != "Interfaces":
            return []
        case (.network, _):
            return [.init("What counts", "1 or more active non-loopback interfaces with an IP address → Detected. 0 → Review if you expected a connection.")]
        case (.security, _):
            return [.init("Expected setting", "Enabled → Expected. Disabled → Review. An unverified status stays Unavailable.")]
        case (.files, _):
            return [.init("What counts as a pass", "The JSON or plist parses, or the supported image header is readable. A parse or header error is flagged for review.")]
        case (.applications, _) where title.hasSuffix(" · signature"):
            return [.init("What counts as a pass", "Local signature verification succeeds. A failed verification is flagged for review.")]
        case (.applications, _) where title.hasSuffix(" · architecture"):
            return [.init("How to judge it", "Compare the listed executable architectures with the Mac’s processor and the app’s stated requirements.")]
        case (.applications, _):
            return [.init("How to judge it", "Compare the reported version and bundle ID with what the developer publishes. These fields are inventory.")]
        case (.hardware, PeripheralDiagnostics.title):
            return [.init("What counts", "This inventory shows devices and relationships macOS reports. Use a functional test to measure actual transfer behavior.")]
        case (.hardware, "Processor"):
            return [.init("How to judge it", "Active and total logical cores describe available CPU capacity. Use the CPU test for a known-answer comparison.")]
        case (.hardware, "Graphics"):
            return [.init("What counts", "An available Metal device can be listed here. The GPU compute test compares actual outputs against a reference.")]
        case (.hardware, _):
            return [.init("How to judge it", "Compare the reported macOS version with the requirements for the app or feature you are troubleshooting.")]
        }
    }
}

private func reportedPercent(after label: String, in text: String) -> Double? {
    let reading: Substring
    if label.isEmpty {
        reading = text[...]
    } else if let range = text.range(of: label) {
        reading = text[range.upperBound...]
    } else {
        return nil
    }
    let parts = reading.split(separator: "%", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, let amount = Double(parts[0]), (0...100).contains(amount) else { return nil }
    return amount / 100
}
