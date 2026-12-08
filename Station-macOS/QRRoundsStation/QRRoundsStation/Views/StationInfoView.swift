import SwiftUI
import QRRoundsCore

/// The station itself: its key's fingerprint, its network name and state, and the backup.
struct StationInfoView: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController

    var body: some View {
        Form {
            Section("Station key") {
                LabeledContent("Fingerprint") {
                    Text(station.fingerprint)
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
                HelpText("A paired phone shows this fingerprint: compare them once. The key was made on this "
                    + "Mac and never leaves it (Keychain, this device only).")
            }
            Section("Network") {
                LabeledContent("Bonjour name", value: station.serviceName)
                LabeledContent("Status", value: model.networkStatus)
                LabeledContent("Phones connected") {
                    Text(station.connectedGuards.isEmpty
                        ? "None" : station.connectedGuards.map(\.name).joined(separator: ", "))
                }
                LabeledContent("Open connections", value: "\(station.openConnections)")
                LabeledContent("Connections refused since the start", value: "\(station.refusedConnections)")
            }
            Section("Backup") {
                if let error = model.saveError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    HelpText("Tried again every second. While it fails, a scan gets no answer: the phone "
                        + "reconnects and the guard scans again.")
                } else if let saved = model.lastSaved {
                    LabeledContent("Last saved", value: saved.formatted(date: .abbreviated, time: .standard))
                }
                HelpText("The log, the checkpoints and the paired phones are saved encrypted (AES-256-GCM, its "
                    + "key in the Keychain, this device only). Log entries are deleted after "
                    + "\(StationLog.retentionDays) days.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Station")
    }
}
