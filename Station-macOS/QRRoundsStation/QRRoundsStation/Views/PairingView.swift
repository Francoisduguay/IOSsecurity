import SwiftUI
import QRRoundsCore

/// Pairing a guard's phone: the pairing QR code while this screen is open, then the comparison code
/// with Approve and Reject.
///
/// Opening the screen shows a code (it works once, for 5 minutes at most, and a new one replaces it
/// after each attempt). Choosing another screen in the sidebar retires it at once, so a photo of it is
/// useless later: `StationSplitView` does that, not `onDisappear`, which SwiftUI may also call when it
/// redraws the window, and which would then replace the code while the supervisor is still looking at it.
struct PairingView: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 32) {
                VStack(spacing: 12) {
                    Text("1. The guard scans this code")
                        .font(.title2.bold())
                    if let code = model.pairingCode {
                        QRCodeView(text: code.text)
                            .frame(width: 280, height: 280)
                        #if DEBUG
                        DebugCodeText(code: code.text)
                        #endif
                        Text("Works once. A new code in \(Text(code.expiresAt, style: .timer)) at most.")
                            .monospacedDigit()
                    } else {
                        ProgressView()
                            .frame(width: 280, height: 280)
                    }
                    HelpText("Station \(station.serviceName). Show this code only to the guard you are pairing, "
                        + "and leave this screen when you are done: the code stops working at once.")
                }
                .frame(width: 320)

                VStack(alignment: .leading, spacing: 12) {
                    Text("2. Compare and approve")
                        .font(.title2.bold())
                    if station.pendingPairings.isEmpty {
                        HelpText("When the guard's phone has scanned the code, it shows a 6-digit code. The same "
                            + "code appears here, with the name the guard typed.")
                    }
                    ForEach(station.pendingPairings) { pending in
                        PendingPairingCard(pending: pending)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(24)
        }
        .navigationTitle("Pair a phone")
        .onAppear {
            // Harmless if called again: while the code works, the station returns the same one.
            model.openPairing()
        }
    }
}

/// A phone waiting for approval. Approve is never the default button: the supervisor must click it.
private struct PendingPairingCard: View {
    @EnvironmentObject private var model: StationModel
    let pending: PendingPairing

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(pending.guardName)
                    .font(.headline)
                Text(Self.spaced(pending.comparisonCode))
                    .font(.system(size: 40, weight: .semibold, design: .monospaced))
                    .textSelection(.disabled)
                // One literal (not "a" + "b"): only then is the timer interpolated as a Text.
                Text("""
                    Approve only if the guard's phone shows the same code and you know this guard. \
                    Refused automatically in \(Text(pending.deadline, style: .timer)).
                    """)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Reject", role: .destructive) {
                        model.reject(pending)
                    }
                    Button("Approve") {
                        model.approve(pending)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }

    /// "042917" → "042 917", as the phone shows it.
    static func spaced(_ code: String) -> String {
        "\(code.prefix(3)) \(code.dropFirst(3))"
    }
}
