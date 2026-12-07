import SwiftUI
import AppKit
import LuciusCore

struct StorageToolsView: View {
    let store: ScanStore
    @State private var confirmVerification = false
    @Binding var expanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                tool("Check connected drives", detail: "Read available SMART data from up to six connected physical drives. USB or Thunderbolt bridges may limit the data macOS can read.") {
                    store.runDiagnostics(scope: "Connected physical drives", determinate: false) { update in
                        let findings = try await StorageDiagnostics.connectedDriveHealth()
                        await update("Drive checks complete", findings, 1)
                    }
                }
                tool("Verify startup filesystem…", detail: "Ask macOS to check the startup volume’s filesystem structure. This is a separate verification from the drive’s SMART check.") {
                    confirmVerification = true
                }
                tool("Verify selected volume…", detail: "Choose a folder on a mounted local volume. macOS verifies that filesystem and its partition map when a single physical disk can be identified.") {
                    pick(directory: true, action: "Verify volume") { url in
                        store.runDiagnostics(scope: "Selected volume verification", determinate: false) { update in
                            await update("Verifying volume and partition map…", [], 0)
                            let findings = try await StorageDiagnostics.verifySelectedVolume(url)
                            await update("Volume verification finished", findings, 1)
                        }
                    }
                }
                tool("Measure a file read…", detail: "Read at most 64 MiB from a local file and report throughput. The selected file is left intact.") {
                    pick(directory: false, action: "Measure") { url in
                        store.runDiagnostics(scope: "Selected file read", determinate: false) { update in
                            await update("Measuring file reads…", [], 0)
                            let findings = try StorageWorkload.read(url)
                            await update("File reading finished", [findings], 1)
                        }
                    }
                }
                tool("Run a 32 MiB write and readback…", detail: "Uses a private temporary file in the selected folder. Lucius reports read and write rates and checks whether all bytes match.") {
                    pick(directory: true, action: "Run write and readback") { url in
                        store.runDiagnostics(scope: "Selected volume round trip", determinate: false) { update in
                            await update("Measuring a temporary write and readback…", [], 0)
                            let result = try StorageWorkload.roundTrip(in: url)
                            await update("Round trip finished", [result], 1)
                        }
                    }
                }
                tool("Inspect USB and Thunderbolt", detail: "Show connected devices, their hubs, and link data macOS reports.") {
                    store.runDiagnostics(scope: "USB and Thunderbolt topology", determinate: false) { update in
                        let result = try await PeripheralDiagnostics.inspect()
                        await update("Checked peripheral topology", [result], 1)
                    }
                }
                Link("Apple’s Disk Utility guide", destination: URL(string: "https://support.apple.com/102611")!)
                    .font(.callout)
            }.padding(.top, 10)
        } label: {
            Label("Storage tools", systemImage: "internaldrive").font(.callout.weight(.semibold))
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).panel()
        .confirmationDialog("Verify the startup filesystem?", isPresented: $confirmVerification, titleVisibility: .visible) {
            Button("Verify") {
                store.runDiagnostics(scope: "Startup filesystem", determinate: false) { update in
                    await update("Verifying the startup filesystem…", [], 0)
                    let finding = try await StorageDiagnostics.verifyStartupFilesystem()
                    await update("Filesystem verification ended", [finding], 1)
                }
            }
        } message: {
            Text("macOS may briefly slow the Mac while it checks the startup volume. Lucius gives this read-only check up to 30 seconds and makes no repairs.")
        }
    }

    private func pick(directory: Bool, action: String, open: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = directory
        panel.canChooseFiles = !directory
        panel.resolvesAliases = false
        panel.prompt = action
        panel.begin { response in
            if response == .OK, let url = panel.url { open(url) }
        }
    }

    private func tool(_ title: String, detail: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(title, action: action).buttonStyle(ActionButton()).disabled(store.isBusy)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct DriveHistoryView: View {
    let title: String
    let entries: [DriveHistoryEntry]

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("Lucius matches recorded readings using a local partition identifier, drive model, and size. Keep a backup if errors appear or increase.")
                    .font(.callout).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
                    GridRow { Text("Report"); Text("Endurance used"); Text("Spare"); Text("Media errors") }
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(entries) { entry in
                        GridRow {
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                            Text(entry.endurance ?? "Unavailable")
                            Text(entry.spare ?? "Unavailable")
                            Text(entry.mediaErrors ?? "Unavailable")
                        }.font(.callout).monospacedDigit()
                    }
                }
                .textSelection(.enabled)
            }.padding(.top, 8)
        } label: {
            Label("\(title) history · \(entries.count) readings", systemImage: "clock.arrow.circlepath")
                .font(.callout.weight(.semibold))
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).panel()
    }
}
