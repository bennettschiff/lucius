import SwiftUI
import AppKit
import UniformTypeIdentifiers
import LuciusCore

struct CheckupView: View {
    @Bindable var store: ScanStore
    @State private var notice: String?
    @State private var choosingPlan = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Checkup").font(.system(size: 30, weight: .semibold))
                    Text("Check for common causes of slowdowns and see which readings need attention.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if !store.isCheckingUp { GuidedCheckupPicker(store: store) }
                if store.isCheckingUp { runningPanel }
                else if store.displayedCheckup != nil {
                    DisclosureGroup("Start another checkup", isExpanded: $choosingPlan) {
                        plans.padding(.top, 16)
                    }.font(.system(size: 14, weight: .medium))
                } else { plans }
                if !store.isCheckingUp, let report = store.displayedCheckup {
                    HStack {
                        Picker("Saved checkup", selection: Binding(get: { report.id }, set: { store.selectedCheckupID = $0 })) {
                            ForEach(store.checkupReports) { item in
                                Text("\(item.plan.title) · \(item.completedAt.formatted(date: .abbreviated, time: .standard))").tag(item.id)
                            }
                        }.frame(maxWidth: 470)
                        Spacer()
                        Button("Export report…") { export(report) }.buttonStyle(ActionButton())
                    }
                    if let notice { Text(notice).font(.callout).foregroundStyle(.secondary) }
                    CheckupResultsView(report: report, history: store.checkupReports) { store.section = $0 }
                        .id(report.id)
                } else if !store.isCheckingUp {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("Your reports are saved on this Mac", systemImage: "internaldrive")
                            .font(.callout).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(32).frame(maxWidth: 1100, alignment: .leading).frame(maxWidth: .infinity)
        }
    }

    private var plans: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 275), spacing: 16, alignment: .topLeading)], spacing: 16) {
            ForEach(CheckupPlan.allCases) { plan in
                VStack(alignment: .leading, spacing: 16) {
                    Label(plan.title, systemImage: plan == .quick ? "sparkle.magnifyingglass" : "cpu")
                        .font(.title2.weight(.semibold))
                    Text(plan.subtitle).font(.system(size: 14)).frame(minHeight: 36, alignment: .topLeading)
                    Text(plan.coverage).font(.system(size: 13)).foregroundStyle(.secondary)
                        .lineSpacing(4).frame(minHeight: 50, alignment: .topLeading)
                    Text(plan == .quick ? "Observes your Mac during normal use." : "Brief CPU and GPU load, a 64 MiB RAM test, and a 10-second sensor sample.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).frame(minHeight: 32, alignment: .topLeading)
                    Button("Start \(plan.title.lowercased())") { notice = nil; choosingPlan = false; store.startCheckup(plan) }
                        .buttonStyle(ActionButton(primary: plan == .quick)).disabled(store.isBusy)
                }.padding(24).frame(maxWidth: .infinity, alignment: .topLeading).panel()
            }
        }
    }

    private var runningPanel: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.checkupPlan.title).font(.title2.weight(.semibold))
                    Text(store.isCancelling ? "Stopping · waiting for the current check to exit…" : store.checkupPhase)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(store.isCancelling ? "Stopping…" : "Stop checkup") { store.cancel() }
                    .buttonStyle(ActionButton()).disabled(store.isCancelling)
            }
            RunProgress(value: store.checkupProgress, color: Theme.cyan)
            Text("Step \(store.checkupStepIndex + 1) of \(store.checkupPlan.steps.count) · progress follows completed work, not a time estimate")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(store.checkupPlan.steps.enumerated()), id: \.element.id) { index, step in
                let result = store.checkupResults.first { $0.step == step }
                HStack {
                    Label(step.title, systemImage: step.symbol)
                    Spacer()
                    Text(result?.summary ?? (index == store.checkupStepIndex ? "Running" : "Queued"))
                        .foregroundStyle(result?.state == .unavailable ? Theme.amber : Theme.dim)
                }.font(.system(size: 13))
            }
        }.padding(24).panel()
    }

    private func export(_ report: CheckupReport) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]; panel.nameFieldStringValue = "Lucius-checkup.md"
        panel.message = "Reports may include device and volume names. Review before sharing."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try report.markdown.write(to: url, atomically: true, encoding: .utf8); notice = "Report saved." }
            catch { notice = "Export failed: \(error.localizedDescription)" }
        }
    }
}

private struct CheckupResultsView: View {
    let report: CheckupReport
    let history: [CheckupReport]
    let open: (WorkspaceSection) -> Void

    private var reviewFindings: [DiagnosticFinding] { report.findings.filter { $0.status == .attention } }
    private var failedTests: [HardwareTestResult] { report.results.compactMap(\.hardware).filter { $0.outcome == .failed } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            summary
            if report.reviewCount > 0 {
                Label("Review first", systemImage: "exclamationmark.triangle")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                if !reviewFindings.isEmpty { DiagnosticGrid(items: reviewFindings, context: report.findings) }
                ForEach(failedTests) { HardwareResultCard(result: $0) }
            }
            if let previous = history.filter({ $0.completed && $0.completedAt <= report.startedAt })
                .max(by: { $0.completedAt < $1.completedAt }), report.completed {
                let rows = DiagnosticReport.compare(report.findings, to: previous.findings)
                if !rows.isEmpty { DiagnosticComparisonView(date: previous.completedAt, rows: rows) }
            }
            Text("Check details").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(report.results) { result in
                CheckupStepView(result: result)
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(report.headline).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            FindingSummary(review: report.reviewCount, unavailable: report.unavailableCount)
            if !report.completed {
                Text("Completed steps are listed below. Expand a step to see what finished.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if report.unavailableCount > 0 {
                Text("Unavailable results leave part of this checkup unknown.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if report.completed && report.reviewCount == 0 {
                Text("These are readings from the checkup. If a symptom returns, run a component scan while it’s happening.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Open Component scan") { open(.scan) }.buttonStyle(ActionButton())
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).panel()
    }
}

private struct CheckupStepView: View {
    let result: CheckupStepResult
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 12) {
                if !result.detail.isEmpty { Text(result.detail).font(.callout).foregroundStyle(.secondary) }
                let otherFindings = result.findings.filter { $0.status != .attention }
                if !otherFindings.isEmpty { DiagnosticGrid(items: otherFindings, context: result.findings) }
                if let hardware = result.hardware, hardware.outcome != .failed { HardwareResultCard(result: hardware) }
                if result.findings.contains(where: { $0.status == .attention }) || result.hardware?.outcome == .failed {
                    Text("Flagged results for this step appear in Review first.").font(.callout).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 12)
        } label: {
            HStack {
                Label(result.step.title, systemImage: result.step.symbol)
                Spacer(minLength: 8)
                Text(result.summary).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }.font(.callout.weight(.medium))
        }.padding(16).panel()
    }
}

private struct GuidedCheckupPicker: View {
    let store: ScanStore
    @State private var selected = GuidedCheckup.slowdown

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What’s happening?").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Picker("Symptom", selection: $selected) {
                    ForEach(GuidedCheckup.allCases) { symptom in
                        Label(symptom.title, systemImage: symptom.symbol).tag(symptom)
                    }
                }.labelsHidden().frame(maxWidth: 315)
                Button("Start guided check") { store.startGuidedCheckup(selected) }
                    .buttonStyle(ActionButton(primary: true)).disabled(store.isBusy)
            }
            Text(selected.coverage).font(.callout).foregroundStyle(.secondary)
        }
        .padding(18).frame(maxWidth: .infinity, alignment: .leading).panel()
    }
}
