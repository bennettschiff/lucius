import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LuciusCore

struct DiagnosticsView: View {
    @Bindable var store: ScanStore
    @State private var showingOptions = false
    @State private var showingStorageTools = false
    @State private var showingNetworkTools = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("System overview").font(.system(size: 29, weight: .semibold))
                        Text(store.isDiagnosing ? store.diagnosticPhase : "Review your Mac’s readings and what they mean.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.isDiagnosing {
                        Button(store.isCancelling ? "Stopping…" : "Cancel") { store.cancel() }.buttonStyle(ActionButton()).disabled(store.isCancelling)
                    } else {
                        Button { store.startDiagnostics() } label: { Label("Run checks", systemImage: "waveform.path.ecg") }
                            .buttonStyle(ActionButton(primary: true)).disabled(store.isBusy || store.selectedChecks.isEmpty)
                    }
                }
                if store.isDiagnosing { DiagnosticsRunPanel(store: store) }
                if !store.isDiagnosing {
                    overviewOptions
                    StorageToolsView(store: store, expanded: $showingStorageTools)
                    networkTools
                }
                if !store.isDiagnosing && !store.diagnosticReports.isEmpty {
                    Picker("Saved overview", selection: Binding(get: { store.diagnosticReport?.startedAt ?? store.diagnosticReports[0].startedAt }, set: { date in
                        if let report = store.diagnosticReports.first(where: { $0.startedAt == date }) { store.showDiagnosticReport(report) }
                    })) {
                        ForEach(store.diagnosticReports, id: \.startedAt) { report in
                            Text([report.guidedCheckup?.title, report.completedAt.formatted(date: .abbreviated, time: .shortened)]
                                .compactMap { $0 }.joined(separator: " · ")).tag(report.startedAt)
                        }
                    }.frame(maxWidth: 480)
                }
                if !store.diagnosticFindings.isEmpty || store.diagnosticReport != nil {
                    findings
                } else if !store.isDiagnosing {
                    ContentUnavailableView("No overview yet", systemImage: "waveform.path.ecg",
                                           description: Text("Run the selected checks or inspect an app or file. Reports are saved on this Mac."))
                        .padding(.vertical, 12)
                }
            }.padding(28).frame(maxWidth: 1180).frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder
    private var overviewOptions: some View {
        if store.diagnosticReport != nil {
            DisclosureGroup(isExpanded: $showingOptions) {
                VStack(alignment: .leading, spacing: 12) {
                    checkSelection
                    selectedChecks
                }.padding(.top, 12)
            } label: {
                Text("Check options · \(store.selectedChecks.count) of \(DiagnosticCategory.systemChecks.count) selected")
                    .font(.callout.weight(.medium))
            }
        } else {
            checkSelection
            selectedChecks
        }
    }

    private var networkTools: some View {
        DisclosureGroup(isExpanded: $showingNetworkTools) {
            VStack(alignment: .leading, spacing: 9) {
                Button("Test DNS, connection, TLS & HTTPS") {
                    store.runDiagnostics(scope: "Active network probe", determinate: false) { update in
                        await update("Testing the connection to www.apple.com…", [], 0)
                        let results = try await ConnectivityLab.run()
                        await update("Connection check finished", results, 1)
                    }
                }.buttonStyle(ActionButton()).disabled(store.isBusy)
                Text("Sends one HTTPS HEAD request to www.apple.com and reports the phases macOS measured. Includes a separate reading of the current Wi-Fi link.")
                    .font(.callout).foregroundStyle(.secondary)
            }.padding(.top, 10)
        } label: {
            Label("Network tools", systemImage: "network").font(.callout.weight(.semibold))
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).panel()
    }

    private var checkSelection: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Systems to check").font(.callout.weight(.semibold))
                Spacer()
                Button("Quick overview") { store.selectedChecks = [.resources, .storage, .power] }
                Button("All system checks") { store.selectedChecks = Set(DiagnosticCategory.systemChecks) }
            }.buttonStyle(.borderless).font(.callout).disabled(store.isBusy)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .topLeading)], alignment: .leading, spacing: 14) {
                ForEach(DiagnosticCategory.systemChecks, id: \.self) { category in
                    Toggle(isOn: Binding(get: { store.selectedChecks.contains(category) }, set: {
                        if $0 { store.selectedChecks.insert(category) } else { store.selectedChecks.remove(category) }
                    })) {
                        Label(category.rawValue, systemImage: category.symbol).font(.system(size: 12))
                    }.toggleStyle(.checkbox).disabled(store.isBusy)
                }
            }
        }.padding(20).panel()
    }

    private var selectedChecks: some View {
        HStack(spacing: 12) {
            Button { choose(applications: true) } label: { Label("Inspect apps…", systemImage: "app.badge.checkmark") }
                .buttonStyle(ActionButton()).disabled(store.isBusy)
            Button { choose(applications: false) } label: { Label("Check files…", systemImage: "doc.text.magnifyingglass") }
                .buttonStyle(ActionButton()).disabled(store.isBusy)
            Spacer()
        }
    }

    private var findings: some View {
        let all = store.diagnosticFindings
        let review = all.filter { $0.status == .attention }
        let unavailable = all.count { $0.status == .unavailable }
        return VStack(alignment: .leading, spacing: 22) {
            if let report = store.diagnosticReport {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) {
                        Text(report.guidedCheckup?.title ?? summaryTitle(for: report)).font(.title2.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { exportReport() } label: { Label("Export…", systemImage: "square.and.arrow.up") }
                            .buttonStyle(ActionButton()).disabled(store.isBusy)
                    }
                    if report.guidedCheckup != nil {
                        Text(summaryTitle(for: report)).font(.callout.weight(.medium))
                    }
                    FindingSummary(review: review.count, unavailable: unavailable)
                    Label(report.scope, systemImage: "checklist").font(.callout).foregroundStyle(.secondary)
                    if !report.completed, store.diagnosticPhase.hasPrefix("Check stopped") {
                        Text(store.diagnosticPhase).font(.callout).foregroundStyle(.secondary)
                    }
                    Text(unavailable > 0
                         ? "Some readings were unavailable. The summary reflects the checks Lucius could assess."
                         : "Results for the checks shown below.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let guided = report.guidedCheckup {
                        Label(guided.nextStep(findings: all), systemImage: "arrow.turn.down.right").font(.callout)
                        if guided.suggestsRecording && review.isEmpty && report.completed {
                            Button("Open Recording") { store.section = .recording }.buttonStyle(ActionButton())
                        }
                    }
                    if let notice = store.exportNotice { Text(notice).font(.callout) }
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading).panel()
            }
            if !review.isEmpty {
                Label("Review first", systemImage: "exclamationmark.triangle")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                DiagnosticGrid(items: review, context: all)
            }
            if let comparison = previousComparison {
                DiagnosticComparisonView(date: comparison.date, rows: comparison.rows)
                    .id(store.diagnosticReport?.startedAt)
            }
            ForEach(DiagnosticCategory.allCases, id: \.self) { category in
                let items = all.filter { $0.category == category && $0.status != .attention }
                if !items.isEmpty {
                    Label(category.rawValue, systemImage: category.symbol)
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    DiagnosticGrid(items: items, context: all)
                }
                if category == .storage, let report = store.diagnosticReport {
                    ForEach(all.filter(\.isDriveHealth)) { finding in
                        let entries = report.driveHistory(for: finding, earlierReports: store.diagnosticReports)
                        if entries.count > 1 {
                            DriveHistoryView(title: finding.title, entries: entries)
                        } else if entries.count == 1 {
                            Text("Another completed check of this drive will add a row to its history.")
                                .font(.callout).foregroundStyle(.secondary)
                        } else if finding.measurements != nil && finding.localDriveKey == nil {
                            Text("macOS did not provide enough identifying information to match this drive across reports.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private var previousComparison: (date: Date, rows: [DiagnosticComparison])? {
        guard let report = store.diagnosticReport else { return nil }
        for candidate in store.diagnosticReports.sorted(by: { $0.completedAt > $1.completedAt }) {
            let rows = report.comparison(to: candidate)
            if !rows.isEmpty { return (candidate.completedAt, rows) }
        }
        return nil
    }

    private func summaryTitle(for report: DiagnosticReport) -> String {
        if !report.completed { return "Partial results" }
        if report.reviewCount > 0 { return "Findings to review" }
        if report.findings.contains(where: \.meritsMonitoring) { return "Thermal pressure worth monitoring" }
        if report.findings.contains(where: { $0.status == .observed }) { return "No issues flagged in available checks" }
        if report.findings.contains(where: { $0.status == .information }) { return "Context readings available" }
        return "No assessments available"
    }

    private func choose(applications: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = applications ? [.applicationBundle] : [.json, .propertyList, .png, .jpeg, .gif]
        panel.message = applications ? "Select up to 10 local apps. Lucius reads metadata and checks signatures; it never launches them." : "Select up to 20 local files, at most 4 MiB each. JSON/plist syntax and image headers are checked. No files are changed."
        panel.prompt = applications ? "Inspect" : "Check"
        panel.begin { response in
            if response == .OK { store.inspectSelected(panel.urls, applications: applications) }
        }
    }

    private func exportReport() {
        guard let report = store.diagnosticReport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Lucius-diagnostics.md"
        panel.message = "Review before sharing: reports can include volume, app and file names. Nothing is uploaded."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try report.markdown.write(to: url, atomically: true, encoding: .utf8)
                store.exportNotice = "Report saved to \(url.lastPathComponent)."
            } catch { store.exportNotice = "Report could not be saved: \(error.localizedDescription)" }
        }
    }
}
