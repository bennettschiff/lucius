import SwiftUI
import Charts
import UniformTypeIdentifiers
import LuciusCore

struct RecordingView: View {
    let store: ScanStore
    @State private var channel: Channel = .cpu
    @State private var exportNotice: String?
    @State private var selectedSecond: Double?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("System recording").font(.system(size: 29, weight: .semibold))
                        Text("Capture one minute while the issue is happening.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.isRecording {
                        Button(store.isCancelling ? "Stopping…" : "Stop and save") { store.cancel() }
                            .buttonStyle(ActionButton()).disabled(store.isCancelling)
                    } else {
                        Button("Record one minute") { exportNotice = nil; selectedSecond = nil; store.startRecording() }
                            .buttonStyle(ActionButton(primary: true)).disabled(store.isBusy)
                    }
                }
                if store.isRecording {
                    VStack(alignment: .leading, spacing: 10) {
                        RunProgress(value: store.recordingProgress, color: Theme.teal)
                        Text("Recording on this Mac. Stopping keeps the samples already captured.")
                            .font(.callout).foregroundStyle(.secondary)
                    }.padding(18).panel()
                    timeline(store.recordingSamples)
                } else if let report = store.displayedRecording {
                    HStack {
                        Picker("Saved recording", selection: Binding(get: { report.id }, set: { store.selectedRecordingID = $0; exportNotice = nil; selectedSecond = nil })) {
                            ForEach(store.recordings) { item in
                                Text(item.startedAt.formatted(date: .abbreviated, time: .standard)).tag(item.id)
                            }
                        }.frame(maxWidth: 450)
                        Spacer()
                        Button("Export CSV…") { export(report) }.buttonStyle(ActionButton())
                    }
                    if let exportNotice { Text(exportNotice).font(.callout).foregroundStyle(.secondary) }
                    summary(report)
                    timeline(report.samples)
                } else {
                    ContentUnavailableView("No recordings yet", systemImage: "waveform.path",
                                           description: Text("System-wide CPU usage, memory pressure, swap activity, and thermal state are sampled about once a second and saved locally."))
                }
            }.padding(28).frame(maxWidth: 1080).frame(maxWidth: .infinity)
        }
    }

    private func summary(_ report: SystemRecording) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(report.completed ? "Recording complete" : "Partial recording").font(.headline)
            Text("\(report.samples.count) of \(SystemRecording.intervalCount) planned samples available")
                .font(.callout).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 8) {
                GridRow {
                    Text("Peak system CPU")
                    Text("Highest memory pressure")
                    Text("Highest thermal state")
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                GridRow {
                    Text(report.peakCPU.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1))) } ?? "Unavailable")
                    Text(report.highestPressure ?? "Unavailable")
                    Text(report.highestThermal ?? "Unavailable")
                }.font(.title3.weight(.semibold))
            }
            if report.pressureSamples > 0 {
                Text("\(report.elevatedPressureSamples) of \(report.pressureSamples) available memory readings were Warning or Critical.")
                    .font(.callout)
            }
            Text("Check whether peaks and state changes line up with when you noticed the problem.")
                .font(.callout).foregroundStyle(.secondary)
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).panel()
    }

    private func timeline(_ samples: [SystemRecordingSample]) -> some View {
        let data = samples.flatMap { channel.points($0) }
        let upper = channel == .cpu ? 100 : max(channel.minimum, data.map(\.value).max() ?? 0)
        let selected = selectedSecond.flatMap { second in
            samples.min(by: { abs($0.seconds - second) < abs($1.seconds - second) })
        } ?? samples.last
        return VStack(alignment: .leading, spacing: 14) {
            Picker("Reading", selection: $channel) {
                ForEach(Channel.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).frame(maxWidth: 620)
            if data.isEmpty {
                Text("No readings for this view yet.").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                Chart {
                    ForEach(data) { point in
                        PointMark(x: .value("Elapsed seconds", point.second), y: .value(channel.rawValue, point.value))
                            .foregroundStyle(by: .value("Reading", point.series))
                    }
                    if let selected {
                        RuleMark(x: .value("Selected sample", selected.seconds)).foregroundStyle(.secondary)
                    }
                }
                .chartXScale(domain: 0...Double(SystemRecording.intervalCount))
                .chartYScale(domain: 0...upper)
                .chartXAxisLabel("Elapsed seconds")
                .chartYAxis {
                    if channel == .states {
                        AxisMarks(values: [0, 1, 2, 3]) { axis in
                            AxisGridLine()
                            if let level = axis.as(Int.self) {
                                AxisValueLabel { Text(["Normal / Nominal", "Warning / Fair", "Serious", "Critical"][min(level, 3)]) }
                            }
                        }
                    } else {
                        AxisMarks()
                    }
                }
                .frame(height: 235)
            }
            Text(channel.detail).font(.callout).foregroundStyle(.secondary)
            if let selected, let last = samples.last {
                if samples.count > 1 {
                    Slider(value: Binding(get: { selectedSecond ?? last.seconds }, set: { selectedSecond = $0 }),
                           in: 0...max(1, last.seconds)) { Text("Select sample") }
                }
                sampleReadout(selected)
            }
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).panel()
    }

    private func sampleReadout(_ sample: SystemRecordingSample) -> some View {
        let cpu = sample.cpuPercent.map { ($0 / 100).formatted(.percent.precision(.fractionLength(1))) } ?? "Unavailable"
        let swapIn = sample.swapInBytesPerSecond.map { ($0 / 1_048_576).formatted(.number.precision(.fractionLength(0...2))) } ?? "Unavailable"
        let swapOut = sample.swapOutBytesPerSecond.map { ($0 / 1_048_576).formatted(.number.precision(.fractionLength(0...2))) } ?? "Unavailable"
        return VStack(alignment: .leading, spacing: 5) {
            Text("Sample at \(sample.seconds, format: .number.precision(.fractionLength(1))) s").font(.callout.weight(.semibold))
            Text("CPU \(cpu) · Memory pressure \(sample.pressure ?? "Unavailable") · Thermal \(sample.thermal)")
            Text("Swap into RAM \(swapIn) · Swap out to disk \(swapOut) (MiB/s)")
        }.font(.callout).monospacedDigit()
    }

    private func export(_ report: SystemRecording) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Lucius-recording.csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try report.csv.write(to: url, atomically: true, encoding: .utf8); exportNotice = "Recording saved." }
            catch { exportNotice = "Could not save the recording. \(error.localizedDescription)" }
        }
    }

    private enum Channel: String, CaseIterable, Identifiable {
        case cpu = "CPU (%)", memory = "Compressed RAM (MiB)", swap = "Swap (MiB/s)", states = "Pressure & thermal"
        var id: Self { self }
        var minimum: Double { self == .states ? 3.35 : 1 }
        var detail: String {
            switch self {
            case .cpu: "100% means all logical cores were busy during that sample."
            case .memory: "RAM occupied by compressed memory. Use this alongside memory pressure."
            case .swap: "Measured data moved per second during each sample window."
            case .states: "Memory pressure and thermal state use different macOS scales. Memory dots sit on the labeled rows. Thermal dots sit just above them so both readings remain visible."
            }
        }
        func points(_ sample: SystemRecordingSample) -> [Point] {
            let values: [(String, Double?)]
            switch self {
            case .cpu: values = [("CPU", sample.cpuPercent)]
            case .memory: values = [("Compressed RAM", sample.compressedBytes.map { Double($0) / 1_048_576 })]
            case .swap: values = [("Into RAM", sample.swapInBytesPerSecond.map { $0 / 1_048_576 }),
                                  ("Out to disk", sample.swapOutBytesPerSecond.map { $0 / 1_048_576 })]
            case .states:
                let thermal = ["Nominal": 0.0, "Fair": 1, "Serious": 2, "Critical": 3]
                let pressure = ["Normal": 0.0, "Warning": 1, "Critical": 3]
                values = [("Memory pressure", sample.pressure.flatMap { pressure[$0] }),
                          ("Thermal state", thermal[sample.thermal].map { $0 + 0.18 })]
            }
            return values.compactMap { series, value in
                value.map { Point(id: "\(sample.interval)-\(series)", second: sample.seconds, value: $0, series: series) }
            }
        }
    }

    private struct Point: Identifiable {
        let id: String
        let second: Double
        let value: Double
        let series: String
    }
}
