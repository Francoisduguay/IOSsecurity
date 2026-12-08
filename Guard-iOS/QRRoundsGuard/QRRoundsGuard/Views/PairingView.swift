import SwiftUI
import QRRoundsCore

/// Pairing this iPhone with the station: the guard types their name and scans the pairing code on
/// the station's screen. Both screens then show the same 6-digit code; the supervisor approves.
struct PairingView: View {
    @ObservedObject var model: GuardModel
    let snapshot: GuardEngine.Snapshot

    var body: some View {
        NavigationStack {
            Form {
                switch snapshot.status {
                case .connecting:
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Connecting to the station… Face ID will be asked.")
                        }
                        Button("Cancel", role: .cancel) {
                            model.cancelPairing()
                        }
                    }
                case let .waitingForApproval(comparisonCode):
                    approvalSection(comparisonCode)
                case .pairingUnconfirmed:
                    unconfirmedSection
                default:
                    startSection
                }
                if let problem = snapshot.problem {
                    Section {
                        ProblemText(problem)
                    }
                }
                if let notice = model.notice {
                    Section {
                        ProblemText(notice)
                    }
                }
                Section {
                    HelpText("This iPhone's key: \(model.guardKeyFingerprint). The station shows the same "
                        + "fingerprint in Guards once you are paired.")
                }
            }
            .navigationTitle("Pair this iPhone")
        }
    }

    private var startSection: some View {
        Section {
            TextField("Your name", text: $model.pairingName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled(true)
            Button("Scan the station's pairing code") {
                model.scanPairingCodeTapped()
            }
            .disabled(model.pairingName.trimmingCharacters(in: .whitespaces).isEmpty)
        } footer: {
            Text("On the station, the supervisor opens \"Pair a phone\". Your name is sent to the station with "
                + "this iPhone's public key; the supervisor can correct it there.")
        }
    }

    private func approvalSection(_ comparisonCode: String) -> some View {
        Section {
            Text(spacedCode(comparisonCode))
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            HStack(spacing: 12) {
                ProgressView()
                Text("Waiting for the supervisor to approve…")
            }
            Button("Cancel", role: .cancel) {
                model.cancelPairing()
            }
        } header: {
            Text("Comparison code")
        } footer: {
            Text("The station must show the same 6 digits. If it doesn't, tap Cancel and tell the supervisor: "
                + "someone else may be answering for the station.")
        }
    }

    private var unconfirmedSection: some View {
        Section {
            Button("Check with the station") {
                model.checkPairing()
            }
            Button("Pair again", role: .destructive) {
                model.cancelPairing()
            }
        } header: {
            Text("The station's answer was lost")
        } footer: {
            Text("The supervisor may have approved this iPhone. \"Check with the station\" connects normally "
                + "(Face ID) to find out. If the station doesn't know this iPhone, pair again.")
        }
    }
}
