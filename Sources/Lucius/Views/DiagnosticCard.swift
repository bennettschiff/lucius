import SwiftUI
import LuciusCore

struct FindingSummary: View {
    let review: Int
    let unavailable: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { counts }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { counts }
        }
        .font(.callout.weight(.medium))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var counts: some View {
        Label("\(review) to review", systemImage: review > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
            .foregroundStyle(review > 0 ? Theme.amber : .secondary)
        Label("\(unavailable) unavailable", systemImage: "questionmark.circle")
            .foregroundStyle(.secondary)
    }
}

struct DiagnosticGrid: View {
    let items: [DiagnosticFinding]
    let context: [DiagnosticFinding]

    var body: some View {
        if items.count == 1, let item = items.first {
            DiagnosticCard(finding: item, context: context)
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 375), spacing: 12, alignment: .topLeading)], spacing: 12) {
                ForEach(items) { DiagnosticCard(finding: $0, context: context) }
            }
        }
    }
}

struct DiagnosticCard: View {
    let finding: DiagnosticFinding
    let context: [DiagnosticFinding]

    private var style: (symbol: String, color: Color) {
        switch finding.status {
        case .attention: ("exclamationmark.triangle.fill", Theme.amber)
        case .unavailable: ("questionmark.circle", .secondary)
        case .observed:
            if finding.category == .network || finding.category == .components { ("dot.radiowaves.left.and.right", Theme.cyan) }
            else { ("checkmark.circle.fill", Theme.green) }
        case .information:
            finding.meritsMonitoring ? ("eye", Theme.cyan) : ("info.circle", .secondary)
        }
    }

    var body: some View {
        let meaning = finding.interpretation(alongside: context)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(finding.displayTitle)
                    .font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Label {
                    Text(finding.statusLabel)
                } icon: {
                    Image(systemName: style.symbol).foregroundStyle(style.color)
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(style.color.opacity(0.10), in: Capsule())
                .fixedSize()
            }
            Text(finding.value)
                .font(.system(size: 20, weight: .semibold)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(finding.references.enumerated()), id: \.offset) { _, reference in
                DiagnosticReferenceView(reference: reference)
            }
            if let headroom = finding.storageHeadroom {
                Text(headroom).font(.callout.weight(.medium))
            }
            if let measurements = finding.measurements {
                let hasSpareScale = measurements.contains { $0.kind == .spareCapacity } && measurements.contains { $0.kind == .spareThreshold }
                let visible = measurements.filter {
                    if !hasSpareScale && ($0.kind == .spareCapacity || $0.kind == .spareThreshold) { return true }
                    return [.wiredMemory, .compressedMemory, .swapIn, .swapOut,
                                                     .mediaErrors, .driveTemperature, .drivePowerOnHours].contains($0.kind)
                }
                if !visible.isEmpty { DiagnosticEvidenceView(measurements: visible, sampleSeconds: finding.sampleSeconds) }
            }
            if let meaning {
                Text(meaning).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let action = finding.nextAction {
                Label(action, systemImage: "arrow.turn.down.right")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if meaning == nil || finding.isDriveHealth || (finding.category == .power && finding.title == "Battery condition") {
                detail
            } else {
                DisclosureGroup("Measurement details") { detail.padding(.top, 5) }
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(17).frame(maxWidth: .infinity, alignment: .topLeading).panel()
    }

    private var detail: some View {
        Text(finding.explanation).font(.callout).foregroundStyle(.secondary)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
