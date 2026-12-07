import SwiftUI
import LuciusCore

struct DiagnosticEvidenceView: View {
    let measurements: [DiagnosticMeasurement]
    let sampleSeconds: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Measured evidence").font(.callout.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let sampleSeconds {
                Text("Swap activity sampled for \(sampleSeconds, format: .number.precision(.fractionLength(2))) s. A quiet sample can miss bursts.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(measurements) { measurement in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(measurement.kind.label).font(.callout.weight(.medium))
                        Spacer(minLength: 8)
                        Text(measurement.formatted).font(.callout.weight(.semibold)).monospacedDigit()
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(measurement.kind.meaning).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.vertical, 5)
    }
}

struct DiagnosticComparisonView: View {
    let date: Date
    let rows: [DiagnosticComparison]

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Text("These are two saved snapshots. Changes in workload, power, or connected devices can explain differences.")
                    .font(.callout).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                    GridRow {
                        Text("Reading")
                        Text("Previous")
                        Text("This report")
                    }
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(rows) { row in
                        GridRow(alignment: .firstTextBaseline) {
                            Text(row.title).fontWeight(.medium)
                            Text(row.previous).foregroundStyle(.secondary)
                            Text(row.current).fontWeight(.semibold)
                        }
                        .font(.callout).monospacedDigit()
                    }
                }.textSelection(.enabled)
            }.padding(.top, 8)
        } label: {
            Label("Compare with \(date.formatted(date: .abbreviated, time: .shortened))", systemImage: "clock.arrow.circlepath")
                .font(.callout.weight(.semibold))
        }
        .padding(16)
        .panel()
    }
}
