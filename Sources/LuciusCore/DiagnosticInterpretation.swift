import Foundation

public extension DiagnosticFinding {
    var displayTitle: String {
        category == .power && title.hasPrefix("InternalBattery-") ? "Battery charge" : title
    }

    var isDriveHealth: Bool {
        category == .storage && (title.hasPrefix(DriveDiagnostics.title) || title.hasPrefix("Drive health") || title.hasPrefix("Connected drives"))
    }

    var isStorageVerification: Bool {
        category == .storage && [StorageDiagnostics.filesystemTitle, StorageDiagnostics.selectedFilesystemTitle,
                                 StorageDiagnostics.partitionTitle].contains(title)
    }

    var isStorageWorkload: Bool {
        category == .storage && [StorageWorkload.readTitle, StorageWorkload.roundTripTitle].contains(title)
    }

    var meritsMonitoring: Bool {
        status == .information && category == .resources && title == "Thermal state" && value == "Fair"
    }

    var statusLabel: String {
        switch status {
        case .attention: "Review"
        case .unavailable: "Unavailable"
        case .information: meritsMonitoring ? "Monitor" : "Context"
        case .observed:
            switch category {
            case .storage where isDriveHealth: "Verified"
            case .storage where isStorageVerification: "Verified"
            case .storage where isStorageWorkload: "Measured"
            case .resources, .storage, .power: "In range"
            case .network where title != "Configured interfaces" && title != "Network path": "Measured"
            case .components, .network: "Detected"
            case .security: "Expected"
            case .applications, .files, .hardware: "Check passed"
            }
        }
    }

    var storagePercentage: String? {
        guard category == .storage, let fraction = availableStorageFraction, (0...1).contains(fraction) else { return nil }
        // Keep a reading just below the review threshold from rounding up to it.
        let display = fraction < DiagnosticRules.lowStorageThreshold ? (fraction * 1000).rounded(.down) / 1000 : fraction
        return display.formatted(.percent.precision(.fractionLength(0...1)))
    }

    func interpretation(alongside findings: [DiagnosticFinding]) -> String? {
        if status == .unavailable { return nil }
        switch (category, title) {
        case (.resources, "Memory pressure"):
            if status == .observed { return "macOS was managing memory comfortably during this check." }
            if value == "Critical" { return "Memory was under heavy strain and apps may have slowed down." }
            return "Memory demand was elevated. Repeated warnings during your usual workload can help explain slowdowns."
        case (.resources, "Installed memory"):
            return "This is the Mac’s total RAM. Memory pressure during your usual workload shows how well that capacity is serving your apps."
        case (.resources, "Swap in use"):
            let pressure = findings.first { $0.category == .resources && $0.title == "Memory pressure" }?.status
            switch pressure {
            case .observed: return "Swap uses startup disk space to support RAM. Memory pressure was normal in this snapshot, so this amount alone gives no reason to act."
            case .attention: return "Swap uses startup disk space to support RAM. Memory pressure was elevated in this snapshot and is the reading to investigate."
            default: return "Swap uses startup disk space to support RAM. Use memory pressure to judge whether your current workload is straining RAM."
            }
        case (.resources, "Thermal state"):
            switch value {
            case "Nominal": return "macOS reported normal thermal conditions during this check."
            case "Fair": return "Thermal pressure was above normal. See whether it drops after your Mac has been idle."
            case "Serious": return "Heat may be affecting performance."
            case "Critical": return "macOS reported critical thermal pressure. Performance may be limited while the Mac cools."
            default: return nil
            }
        case (.power, "Battery condition"):
            return status == .observed
                ? "macOS reported normal battery condition. Maximum capacity estimates a full charge compared with when the battery was new. Expected cycle limits vary by Mac model."
                : "macOS reported a battery condition worth checking. Check the current condition in Battery settings, especially if runtime has dropped or the Mac shuts down unexpectedly."
        case (.power, _) where displayTitle == "Battery charge":
            return "This is the charge available right now. Battery condition and maximum capacity describe wear over time."
        case (.network, _) where title != "Configured interfaces" && title != "Interfaces":
            return nil
        case (.network, _):
            return status == .attention ? "No active interface with an IP address was found. This is expected if you meant to be offline."
                : "macOS found an active interface with an IP address. Internet access and Wi-Fi quality are outside this check’s scope."
        case (.security, "FileVault"):
            return status == .observed ? "FileVault is enabled for the startup disk."
                : "FileVault is off. Review whether your Mac needs the additional startup-disk protection it provides."
        case (.security, "System Integrity Protection"):
            return status == .observed ? "macOS reports protection for critical system files and processes is enabled."
                : "Protection for some critical system files and processes is disabled. Check whether this was intentional."
        case (.security, "Gatekeeper assessments"):
            return status == .observed ? "macOS reports its app assessment policy is enabled."
                : "macOS reports app assessments are disabled. Review whether this was intentional."
        case (.storage, _) where isStorageVerification || isStorageWorkload:
            return nil
        case (.storage, _) where isDriveHealth:
            return status == .observed ? "The drive reports a verified SMART status. The counters show what the drive made available for this check."
                : "The SMART status or a drive-reported counter needs review."
        case (.storage, _):
            let threshold = DiagnosticRules.lowStorageThreshold.formatted(.percent)
            return status == .attention
                ? "Available space is below Lucius’s \(threshold) review threshold. Low space can leave less room for updates and temporary files."
                : "Available space meets Lucius’s \(threshold) free-space guideline."
        default:
            return nil
        }
    }

    var nextAction: String? {
        guard status == .attention else { return nil }
        switch (category, title) {
        case (.resources, "Memory pressure"):
            return "Open Activity Monitor → Memory while the slowdown is happening. Quit apps you no longer need and see whether pressure falls."
        case (.resources, "Thermal state"):
            return "Pause demanding work, keep the Mac ventilated, and check again after it cools. If this recurs while idle, consider Apple Diagnostics."
        case (.storage, _) where isStorageVerification || isStorageWorkload:
            return "Back up important files, then follow Apple’s Disk Utility guidance."
        case (.storage, _) where isDriveHealth:
            return "Make sure your backup is current. Record this report and compare the drive’s readings before deciding whether it needs service."
        case (.storage, "Startup volume"):
            return "Open System Settings → General → Storage to see what is using space."
        case (.storage, _):
            return "Review what is using space on this volume in Finder."
        case (.power, "Battery condition"):
            return "Open System Settings → Battery and review Battery Health or any service message."
        case (.network, "DNS lookup"):
            return "Check the network’s DNS configuration or retry on a different connection."
        case (.network, "TLS handshake"):
            return "Check the system clock and whether the current network or VPN intercepts HTTPS."
        case (.network, "HTTPS response"):
            return "Compare the failed stage above or try the same site in a browser."
        case (.network, _):
            return "If you expected a connection, check Wi-Fi or Ethernet in System Settings → Network."
        case (.security, "FileVault"):
            return "Review FileVault in System Settings → Privacy & Security."
        case (.security, "System Integrity Protection"):
            return "If this is a managed Mac, check with your administrator before changing its configuration."
        case (.applications, _):
            return "If you expected a signed release, compare it with a fresh copy from the developer."
        case (.files, _):
            return "Open the file in its original app or compare it with a known-good copy."
        default:
            return nil
        }
    }

    internal func markdown(title: String, alongside findings: [DiagnosticFinding]) -> String {
        var sections = ["### \(title)", "\(statusLabel) · \(value)"]
        sections += references.map(\.plainText)
        if let storageHeadroom { sections.append(storageHeadroom) }
        if let sampleSeconds { sections.append("Swap activity sample: \(sampleSeconds.formatted(.number.precision(.fractionLength(2)))) s.") }
        if let measurements {
            sections.append(measurements.map { "- \($0.kind.label) — \($0.formatted). \($0.kind.meaning)" }.joined(separator: "\n"))
        }
        if let context = interpretation(alongside: findings) { sections.append(context) }
        if let nextAction { sections.append("Next step: \(nextAction)") }
        sections += [explanation, "Observed: \(checkedAt.formatted(.iso8601))"]
        return sections.joined(separator: "\n\n")
    }
}
