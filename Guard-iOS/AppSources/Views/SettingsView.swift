import SwiftUI
import QRRoundsCore

/// The keys' fingerprints (to compare with the station's screens), the privacy text, and unpairing.
struct SettingsView: View {
    @ObservedObject var model: GuardModel
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingUnpair = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("This iPhone's key") {
                        Text(model.guardKeyFingerprint)
                            .font(.footnote.monospaced())
                            .multilineTextAlignment(.trailing)
                    }
                    if let pairing = model.snapshot?.pairing {
                        LabeledContent("Guard", value: pairing.guardName)
                        LabeledContent("Station", value: pairing.serviceName)
                        LabeledContent("Station's key") {
                            Text(KeyFingerprint.text(for: pairing.stationKey))
                                .font(.footnote.monospaced())
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Scans signed", value: "\(model.snapshot?.counter ?? 0)")
                    }
                } header: {
                    Text("Keys")
                } footer: {
                    Text("The station shows the same fingerprints: this iPhone's in Guards, its own in Station. If "
                        + "they differ, stop and tell the supervisor.")
                }

                Section {
                    NavigationLink("Votre position pendant les rondes") {
                        ScrollView {
                            ConsentText()
                                .padding()
                        }
                    }
                    if model.consentGiven {
                        Button("Withdraw my consent") {
                            model.withdrawConsent()
                        }
                    }
                } header: {
                    Text("Privacy")
                } footer: {
                    Text(model.consentGiven
                         ? "You accepted this text. Withdrawing it stops the app from reading your position "
                            + "(checkpoints with a zone will then be refused). iOS's own setting is in Settings "
                            + "› QR Rounds › Location."
                         : "You haven't accepted this text: the app doesn't read your position.")
                }

                if model.snapshot?.pairing != nil {
                    Section {
                        Button("Unpair this iPhone", role: .destructive) {
                            confirmingUnpair = true
                        }
                    } footer: {
                        Text("Deletes this iPhone's key, the pairing and the scan counter. Ask the supervisor to "
                            + "revoke this iPhone on the station too.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .confirmationDialog("Unpair this iPhone?", isPresented: $confirmingUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) {
                    model.unpair()
                }
            } message: {
                Text("Its key is deleted for good. To scan again, pair it again with the supervisor.")
            }
        }
    }
}
