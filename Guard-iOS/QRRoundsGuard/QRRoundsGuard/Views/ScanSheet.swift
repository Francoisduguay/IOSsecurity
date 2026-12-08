import SwiftUI

/// The camera, for a pairing code or a checkpoint code. In the Simulator (Debug builds only), which has
/// no camera: a field to paste the code's text instead (the station shows it in its Debug builds).
struct ScanSheet: View {
    @ObservedObject var model: GuardModel
    let purpose: GuardModel.ScanPurpose
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            scanner
                .navigationTitle(purpose == .pairing ? "Station's pairing code" : "Checkpoint code")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                    }
                }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @State private var pasted = ""

    private var scanner: some View {
        Form {
            Section {
                TextField("Paste the code's text", text: $pasted, axis: .vertical)
                    .font(.footnote.monospaced())
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .lineLimit(3...8)
                Button("Use this code") {
                    model.codeScanned(pasted.trimmingCharacters(in: .whitespacesAndNewlines), purpose: purpose)
                }
                .disabled(pasted.isEmpty)
            } header: {
                Text("Simulator: no camera")
            } footer: {
                Text("Debug builds only. On the Mac, the station (Debug build) shows each code's text under the "
                    + "QR code: select it, copy it, and paste it here (the Simulator shares the Mac's clipboard).")
            }
        }
    }
    #else
    private var scanner: some View {
        QRScannerView { text in
            model.codeScanned(text, purpose: purpose)
        }
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: .bottom) {
            Text(purpose == .pairing
                 ? "Point the camera at the pairing code on the station's screen."
                 : "Point the camera at the checkpoint's QR code.")
                .font(.callout.bold())
                .foregroundStyle(.white)
                .padding(12)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(.bottom, 32)
        }
    }
    #endif
}
