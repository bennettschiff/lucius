import XCTest
import Foundation
import Darwin
@testable import LuciusCore

private actor FindingCollector {
    var values: [DiagnosticFinding] = []
    func append(_ findings: [DiagnosticFinding]) { values += findings }
}

final class DiagnosticTests: XCTestCase {
    func testUnknownPressureAndInvalidCapacityStayUnknown() {
        XCTAssertEqual(DiagnosticRules.pressure(nil).0, .unavailable)
        XCTAssertEqual(DiagnosticRules.pressure(0).0, .unavailable)
        XCTAssertEqual(DiagnosticRules.pressure(2).0, .attention)
        XCTAssertEqual(DiagnosticRules.pressure(4).0, .attention)
        XCTAssertEqual(DiagnosticRules.storageStatus(available: 2, total: 0), .unavailable)
        XCTAssertEqual(DiagnosticRules.storageStatus(available: 101, total: 100), .unavailable)
        XCTAssertEqual(DiagnosticRules.storageStatus(available: -1, total: 100), .unavailable)
        XCTAssertEqual(DiagnosticRules.storageStatus(available: 9, total: 100), .attention)
        XCTAssertEqual(DiagnosticRules.storageStatus(available: 10, total: 100), .observed)
        XCTAssertEqual(DiagnosticRules.batteryStatus("Good"), .observed)
        XCTAssertEqual(DiagnosticRules.batteryStatus("Service Recommended"), .attention)
        XCTAssertEqual(DiagnosticRules.batteryStatus("Unrecognized state"), .unavailable)
    }

    func testSwapInterpretationUsesPressureFromTheSameReport() {
        let swap = DiagnosticFinding(.resources, "Swap in use", .information, "5.9 GB", "Sample swap")
        let normal = DiagnosticFinding(.resources, "Memory pressure", .observed, "Normal", "Sample pressure")
        let elevated = DiagnosticFinding(.resources, "Memory pressure", .attention, "Warning", "Sample pressure")
        XCTAssertEqual(swap.statusLabel, "Context")
        XCTAssertTrue(swap.interpretation(alongside: [normal])?.contains("pressure was normal") == true)
        XCTAssertTrue(swap.interpretation(alongside: [elevated])?.contains("pressure was elevated") == true)
        XCTAssertFalse(swap.interpretation(alongside: [])?.contains("pressure was") == true)
    }

    func testStorageContextSurvivesExportAndLegacyReportsStillDecode() throws {
        let finding = DiagnosticFinding(.storage, "Startup volume", .attention, "46 GB available", "Sample capacity",
                                        availableStorageFraction: 0.09999)
        let encoded = try JSONEncoder().encode(finding)
        let restored = try JSONDecoder().decode(DiagnosticFinding.self, from: encoded)
        XCTAssertEqual(restored.availableStorageFraction, 0.09999)
        XCTAssertNotEqual(restored.storagePercentage, 0.1.formatted(.percent))
        XCTAssertTrue(restored.interpretation(alongside: [])?.contains(0.1.formatted(.percent)) == true)
        XCTAssertTrue(restored.markdown(title: "Storage", alongside: []).contains("System Settings"))

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "availableStorageFraction")
        let oldFinding = try JSONDecoder().decode(DiagnosticFinding.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(oldFinding.storagePercentage)
        XCTAssertEqual(oldFinding.statusLabel, "Review")
        XCTAssertEqual(oldFinding.interpretation(alongside: []), restored.interpretation(alongside: []))
    }

    func testReferenceScalesDistinguishThresholdsFromReportedStates() throws {
        let fair = DiagnosticFinding(.resources, "Thermal state", .information, "Fair", "Sample thermal state")
        let thermal = try XCTUnwrap(fair.references.first)
        guard case let .stages(stages, current) = thermal.scale else { return XCTFail("Expected thermal levels") }
        XCTAssertEqual(stages.map(\.label), ["Nominal", "Fair", "Serious", "Critical"])
        XCTAssertEqual(current, 1)

        let battery = DiagnosticFinding(.power, "Battery condition", .observed, "Good",
                                        "Cycle count: 246. Maximum capacity: 94%.", batteryCycleLimit: 1_000)
        let capacity = try XCTUnwrap(battery.references.first { $0.title == "Maximum capacity" })
        guard case let .number(value, maximum, cutoff, reviewBelow, _) = capacity.scale else { return XCTFail("Expected capacity scale") }
        XCTAssertEqual(value, 0.94)
        XCTAssertEqual(maximum, 1)
        XCTAssertEqual(cutoff, 0.8)
        XCTAssertNil(reviewBelow, "Apple’s reference is not Lucius’s review threshold")

        let cpu = Scanner.cpuReference(sustained: 118)
        guard case let .number(value, maximum, cutoff, reviewBelow, _) = cpu.scale else { return XCTFail("Expected CPU scale") }
        XCTAssertEqual(value, 118)
        XCTAssertEqual(maximum, 118, "Multicore percentages can exceed 100%")
        XCTAssertEqual(cutoff, Scanner.elevatedCPUPercent)
        XCTAssertEqual(reviewBelow, false)
    }

    func testDriveEvidenceUsesOnlyReportedNumbersAndKeepsFailureDistinct() throws {
        let stores = [["APFSPhysicalStore": "disk0s2"], ["APFSPhysicalStore": "disk0s3"], ["APFSPhysicalStore": "-f"]]
        XCTAssertEqual(DriveDiagnostics.physicalDisks(for: ["APFSPhysicalStores": stores]), ["disk0"])
        let counters: [String: Any] = [
            "PERCENTAGE_USED": 1, "AVAILABLE_SPARE": 99, "AVAILABLE_SPARE_THRESHOLD": 99,
            "MEDIA_ERRORS_0": 0, "MEDIA_ERRORS_1": 0, "TEMPERATURE": 306
        ]
        let verified = DriveDiagnostics.finding(for: [
            "SMARTStatus": "Verified", "SMARTDeviceSpecificKeysMayVaryNotGuaranteed": counters
        ])
        XCTAssertEqual(verified.status, .observed)
        XCTAssertEqual(verified.measurements?.first(where: { $0.kind == .driveTemperature })?.amount, 33)
        XCTAssertEqual(verified.measurements?.first(where: { $0.kind == .mediaErrors })?.amount, 0)

        var degraded = counters
        degraded["AVAILABLE_SPARE"] = 98
        degraded["MEDIA_ERRORS_0"] = 4
        let review = DriveDiagnostics.finding(for: [
            "SMARTStatus": "Verified", "SMARTDeviceSpecificKeysMayVaryNotGuaranteed": degraded
        ])
        XCTAssertEqual(review.status, .attention)
        XCTAssertTrue(review.explanation.contains("Spare capacity is below"))
        XCTAssertTrue(review.explanation.contains("media errors"))

        let unsupported = DriveDiagnostics.finding(for: ["SMARTStatus": "Not Supported"])
        XCTAssertEqual(unsupported.status, .unavailable)
        XCTAssertNil(unsupported.measurements)
        XCTAssertEqual(DriveDiagnostics.finding(for: ["SMARTStatus": "Failing"]).status, .attention)
    }

    func testSwapTrafficUsesWindowDeltaRatherThanLifetimeCounters() {
        let first = MemoryDiagnostics.Snapshot(wired: 0, compressed: 0, swapIns: 500, swapOuts: 1000, pageSize: 16_384)
        let next = MemoryDiagnostics.Snapshot(wired: 0, compressed: 0, swapIns: 500, swapOuts: 1002, pageSize: 16_384)
        XCTAssertEqual(next.traffic(since: first).map(\.amount), [0, 32_768])
        XCTAssertTrue(first.traffic(since: next).isEmpty)
        XCTAssertNil(MemoryDiagnostics.Snapshot.bytes(.max, pageSize: 16_384))
    }

    func testComparisonIgnoresFuturePartialAndUnavailableReadings() {
        let normal = DiagnosticFinding(.resources, "Memory pressure", .observed, "Normal", "Snapshot")
        let warning = DiagnosticFinding(.resources, "Memory pressure", .attention, "Warning", "Snapshot")
        let missing = DiagnosticFinding(.resources, "Swap in use", .unavailable, "Unknown", "Snapshot")
        let t = Date()
        let older = DiagnosticReport(startedAt: t - 4, completedAt: t - 2, scope: "Older", completed: true, findings: [normal, missing])
        let current = DiagnosticReport(startedAt: t, completedAt: t + 2, scope: "New", completed: true, findings: [warning, missing])
        let partial = DiagnosticReport(startedAt: t - 4, completedAt: t - 2, scope: "Older", completed: false, findings: [normal])
        XCTAssertEqual(current.comparison(to: older).map(\.previous), ["Normal"])
        XCTAssertEqual(current.comparison(to: older).map(\.current), ["Warning"])
        XCTAssertTrue(older.comparison(to: current).isEmpty)
        XCTAssertTrue(current.comparison(to: partial).isEmpty)
    }

    func testStorageVerificationNeverPromotesIncompleteWorkToPass() {
        func finding(_ output: String, exit: Int32, interrupted: Bool = false) -> DiagnosticFinding {
            StorageDiagnostics.verificationFinding(.init(output: Data(output.utf8), exitCode: exit, interrupted: interrupted))
        }
        XCTAssertEqual(finding("Finished file system verification", exit: 0).status, .observed)
        XCTAssertEqual(finding("Volume was found to be corrupt", exit: 8).status, .attention)
        XCTAssertEqual(finding("Cannot unmount volume", exit: 1).status, .unavailable)
        XCTAssertEqual(finding("Volume was found to be corrupt", exit: 8, interrupted: true).status, .unavailable)
    }

    func testDriveHistoryRequiresUniqueStableMatchAndDoesNotTreatMissingCounterAsZero() {
        func report(_ offset: TimeInterval, findings: [DiagnosticFinding]) -> DiagnosticReport {
            let start = Date(timeIntervalSince1970: offset)
            return .init(startedAt: start, completedAt: start + 1, scope: "Storage", completed: true, findings: findings)
        }
        func drive(_ title: String, key: String?, errors: Int64?) -> DiagnosticFinding {
            let measured = [.init(.enduranceUsed, 1) as DiagnosticMeasurement] + (errors.map { [.init(.mediaErrors, $0)] } ?? [])
            return .init(.storage, title, .observed, "Verified", "", measurements: measured, localDriveKey: key)
        }
        let original = drive("Drive health · disk0", key: "disk-fingerprint", errors: nil)
        let sameDriveNewName = drive("Drive health · disk4", key: "disk-fingerprint", errors: 0)
        let otherDriveSameName = drive("Drive health · disk4", key: "different-fingerprint", errors: 10)
        let current = report(30, findings: [sameDriveNewName])
        let rows = current.driveHistory(for: sameDriveNewName, earlierReports: [
            report(10, findings: [original]), report(20, findings: [otherDriveSameName]),
            report(25, findings: [original, sameDriveNewName])
        ])
        XCTAssertEqual(rows.count, 2)
        XCTAssertNil(rows.first?.mediaErrors)
        XCTAssertEqual(rows.last?.mediaErrors, "0")
        XCTAssertFalse(current.markdown.contains("disk-fingerprint"))
    }

    func testRecordingCpuUsesTickDeltasAndCancellationReturnsPromptly() async {
        let before = SystemRecording.CPUTicks(active: [UInt32.max - 1, 9, 0], idle: 92)
        let after = SystemRecording.CPUTicks(active: [2, 9, 0], idle: 96)
        XCTAssertEqual(after.percent(since: before), 50)
        XCTAssertNil(before.percent(since: before))
        let task = Task { await SystemRecording.record { _ in } }
        task.cancel()
        let report = await task.value
        XCTAssertFalse(report.completed)
        XCTAssertTrue(report.samples.isEmpty)
    }

    func testGuidedCheckupReportsRoundTripAndPrioritizeFlaggedStorage() throws {
        let low = DiagnosticFinding(.storage, "Startup volume", .attention, "9% available", "")
        let report = DiagnosticReport(startedAt: Date(), completedAt: Date(), scope: "Storage", completed: true,
                                      findings: [low], guidedCheckup: .storage)
        let restored = try JSONDecoder().decode(DiagnosticReport.self, from: JSONEncoder().encode(report))
        XCTAssertEqual(restored.guidedCheckup, .storage)
        XCTAssertTrue(restored.markdown.contains("System Settings"))
        XCTAssertEqual(GuidedCheckup.connection.categories, [.network])
    }

    func testBoundedStorageRoundTripLeavesNoFileAndReadPreservesOriginal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("sample")
        let original = Data(repeating: 42, count: 32_768)
        try original.write(to: file)
        let read = try StorageWorkload.read(file)
        XCTAssertEqual(read.status, .observed)
        XCTAssertTrue(read.explanation.contains("bytes from the beginning"))
        XCTAssertEqual(try Data(contentsOf: file), original)

        let write = try StorageWorkload.roundTrip(in: folder)
        XCTAssertEqual(write.status, .observed, write.explanation)
        XCTAssertEqual(write.value, "SHA-256 matched")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["sample"])
    }

    func testPeripheralTopologyPreservesReportedRelationshipAndSpeed() {
        let rows = PeripheralDiagnostics.topology(usb: [["_name": "USB Hub", "_items": [
            ["_name": "Storage bridge", "device_speed": "up_to_5_gb/s", "serial_num": "do not export"]
        ]]], thunderbolt: [])
        XCTAssertEqual(rows, ["USB → USB Hub", "USB → USB Hub → Storage bridge · up to 5 gb/s"])
        XCTAssertFalse(rows.joined().contains("do not export"))
        XCTAssertEqual(ConnectivityLab.failedStage(.cannotFindHost), "DNS lookup")
        XCTAssertEqual(ConnectivityLab.failedStage(.serverCertificateUntrusted), "TLS handshake")
        XCTAssertNil(ConnectivityLab.failedStage(.timedOut))
    }

    func testLiveLowImpactDiagnosticTools() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LUCIUS_DEEP_DIAGNOSTICS_SMOKE"] == "1",
                          "Opt in to a local topology check and one HEAD request to www.apple.com")
        let volume = try await StorageDiagnostics.verifySelectedVolume(FileManager.default.temporaryDirectory)
        XCTAssertEqual(volume.first?.title, StorageDiagnostics.selectedFilesystemTitle)
        for finding in volume { print("Selected volume smoke: \(finding.status.rawValue) | \(finding.value)") }

        let topology = try await PeripheralDiagnostics.inspect()
        print("Topology smoke: \(topology.status.rawValue) | \(topology.value)")
        let findings = try await ConnectivityLab.run()
        XCTAssertEqual(findings.count, 6)
        XCTAssertTrue(findings.contains { $0.title == "HTTPS response" })
        for finding in findings { print("Connection smoke: \(finding.title) | \(finding.status.rawValue) | \(finding.value)") }
    }

    func testCommandTimeoutReapsOwnedChild() async throws {
        let result = try await DiagnosticCommand.run("/bin/sh", ["-c", "echo $$; exec /bin/sleep 20"], seconds: 0.1)
        XCTAssertTrue(result.interrupted)
        let pid = try XCTUnwrap(Int32(result.text))
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testCommandOutputLimitDoesNotDeadlock() async throws {
        let result = try await DiagnosticCommand.run("/usr/bin/head", ["-c", "1048576", "/dev/zero"], seconds: 2, outputLimit: 1024)
        XCTAssertTrue(result.interrupted)
        XCTAssertEqual(result.output.count, 1024)
    }

    func testTimeoutAlsoStopsOwnedDescendants() async throws {
        let result = try await DiagnosticCommand.run("/bin/sh", ["-c", "echo $$; /bin/sleep 20 & wait"], seconds: 0.1)
        XCTAssertTrue(result.interrupted)
        let group = try XCTUnwrap(Int32(result.text))
        for _ in 0..<50 {
            if kill(-group, 0) == -1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(kill(-group, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testCancellationReapsOwnedChild() async throws {
        let pidFile = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: pidFile) }
        let task = Task {
            try await DiagnosticCommand.run("/bin/sh", ["-c", "echo $$ > \"$1\"; exec /bin/sleep 20", "fixture", pidFile.path], seconds: 5)
        }
        for _ in 0..<50 {
            if FileManager.default.fileExists(atPath: pidFile.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch is CancellationError { }
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testSelectedFilesAreBoundedAndNeverModified() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let valid = folder.appendingPathComponent("valid.json")
        let invalid = folder.appendingPathComponent("invalid.json")
        let large = folder.appendingPathComponent("large.json")
        let link = folder.appendingPathComponent("link.json")
        let original = Data("{\"value\": 123}".utf8)
        try original.write(to: valid)
        try Data("{broken".utf8).write(to: invalid)
        try Data(repeating: 32, count: 4_194_305).write(to: large)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: valid)
        XCTAssertEqual(SelectedDiagnostics.validateFile(valid).status, .observed)
        XCTAssertEqual(SelectedDiagnostics.validateFile(invalid).status, .attention)
        XCTAssertEqual(SelectedDiagnostics.validateFile(large).status, .unavailable)
        XCTAssertEqual(SelectedDiagnostics.validateFile(link).status, .unavailable)
        XCTAssertEqual(SelectedDiagnostics.validateFile(folder.appendingPathComponent("missing.json")).status, .unavailable)
        XCTAssertEqual(try Data(contentsOf: valid), original)
    }

    func testReportPreservesPartialAndUnknownResults() throws {
        let report = DiagnosticReport(startedAt: Date(), completedAt: Date(), scope: "Fixture", completed: false,
                                      findings: [.init(.power, "Battery", .unavailable, "Unknown", "Not exposed")])
        let decoded = try JSONDecoder().decode(DiagnosticReport.self, from: JSONEncoder().encode(report))
        XCTAssertFalse(decoded.completed)
        XCTAssertEqual(decoded.unavailableCount, 1)
        XCTAssertEqual(decoded.reviewCount, 0)
        XCTAssertTrue(decoded.markdown.contains("partial results"))
        XCTAssertTrue(decoded.markdown.contains("Unavailable"))
    }

    func testLiveConsumerWorkflows() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LUCIUS_WORKFLOW_SMOKE"] == "1",
                          "Opt in to the one-minute recording and read-only startup filesystem check")
        let route = try await ConnectionDiagnostics.path()
        XCTAssertFalse(route.value.isEmpty)
        print("Workflow smoke: network path — \(route.value)")

        let stoppedTask = Task { await SystemRecording.record { _ in } }
        try await Task.sleep(for: .milliseconds(2200))
        stoppedTask.cancel()
        let stopped = await stoppedTask.value
        XCTAssertFalse(stopped.completed)
        XCTAssertFalse(stopped.samples.isEmpty)

        let recording = await SystemRecording.record { _ in }
        XCTAssertTrue(recording.completed)
        XCTAssertGreaterThanOrEqual(recording.samples.count, 50)
        XCTAssertEqual(Set(recording.samples.map(\.interval)).count, recording.samples.count)
        XCTAssertNotNil(recording.peakCPU)
        XCTAssertEqual(recording.csv.split(separator: "\n").count, recording.samples.count + 1)
        print("Workflow smoke: recording — \(recording.samples.count) full and \(stopped.samples.count) stopped samples")

        let firstStarted = Date()
        let first = try await StorageDiagnostics.connectedDriveHealth()
        let report = DiagnosticReport(startedAt: firstStarted, completedAt: Date(), scope: "Drives", completed: true, findings: first)
        let secondStarted = Date()
        let second = try await StorageDiagnostics.connectedDriveHealth()
        let secondReport = DiagnosticReport(startedAt: secondStarted, completedAt: Date(), scope: "Drives", completed: true, findings: second)
        XCTAssertFalse(second.isEmpty)
        let historyCount = second.map { secondReport.driveHistory(for: $0, earlierReports: [report]).count }.max() ?? 0
        print("Workflow smoke: connected drives — \(second.map(\.value).joined(separator: ", ")), \(historyCount) matching history entries")

        let verification = try await StorageDiagnostics.verifyStartupFilesystem()
        XCTAssertEqual(verification.title, StorageDiagnostics.filesystemTitle)
        XCTAssertFalse(verification.explanation.isEmpty)
        print("Workflow smoke: filesystem — \(verification.value)")
    }

    func testLiveReadOnlyChecksReportEveryRequestedCategory() async throws {
        let collector = FindingCollector()
        try await SystemDiagnostics.run(categories: DiagnosticCategory.systemChecks) { _, findings in
            await collector.append(findings)
        }
        let findings = await collector.values
        XCTAssertEqual(Set(findings.map(\.category)), Set(DiagnosticCategory.systemChecks))
        XCTAssertTrue(findings.allSatisfy { !$0.value.isEmpty && !$0.explanation.isEmpty })
        for finding in findings { print("Diagnostic smoke: \(finding.title) | \(finding.status.rawValue) | \(finding.value)") }
    }
}
