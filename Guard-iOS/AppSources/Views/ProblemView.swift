import SwiftUI

/// The app can't run as it is: the reason, and what the guard can do (fail secure: the app never
/// "repairs" a doubtful state on its own).
struct ProblemView: View {
    @ObservedObject var model: GuardModel
    let message: String
    let canUnpair: Bool
    @State private var confirmingUnpair = false

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 56))
                .foregroundStyle(.red)
            Text("QR Rounds can't start")
                .font(.title2.bold())
            Text(message)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Try again") {
                model.start()
            }
            .buttonStyle(.borderedProminent)
            if canUnpair {
                Button("Unpair and start again", role: .destructive) {
                    confirmingUnpair = true
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(32)
        .confirmationDialog("Unpair this iPhone?", isPresented: $confirmingUnpair, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) {
                model.unpair()
            }
        } message: {
            Text("Its key, pairing and scan counter are deleted. Ask the supervisor to revoke this iPhone on "
                + "the station, then pair it again.")
        }
    }
}
