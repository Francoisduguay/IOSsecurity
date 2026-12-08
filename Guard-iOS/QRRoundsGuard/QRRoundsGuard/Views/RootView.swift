import SwiftUI

/// Chooses the screen: a startup problem, pairing, or the round. Hides everything when the app is
/// not active, so the app switcher never shows a scan, a name or a code (slide 19).
struct RootView: View {
    @ObservedObject var model: GuardModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if model.isSimulatorKey {
                    SimulatorBanner()
                }
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if scenePhase != .active {
                PrivacyCover()
            }
        }
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .scanner(let purpose):
                ScanSheet(model: model, purpose: purpose)
            case .consent:
                ConsentView(model: model)
                    .interactiveDismissDisabled()
            case .settings:
                SettingsView(model: model)
            }
        }
        .onChange(of: scenePhase) { newPhase in
            model.scenePhaseChanged(newPhase)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .starting:
            ProgressView("Starting…")
        case let .problem(message, canUnpair):
            ProblemView(model: model, message: message, canUnpair: canUnpair)
        case .running:
            if let snapshot = model.snapshot {
                if snapshot.pairing == nil {
                    PairingView(model: model, snapshot: snapshot)
                } else {
                    RoundView(model: model, snapshot: snapshot)
                }
            } else {
                ProgressView("Starting…")
            }
        }
    }
}

/// Shown over the app whenever it is not active: the app switcher's picture of the app is this.
private struct PrivacyCover: View {
    var body: some View {
        ZStack {
            Color(.systemBackground)
            VStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 48))
                Text("QR Rounds")
                    .font(.title2.bold())
            }
            .foregroundStyle(.secondary)
        }
        .ignoresSafeArea()
    }
}

/// Debug builds in the Simulator only: the guard's key is a software key, not in a Secure Enclave.
private struct SimulatorBanner: View {
    var body: some View {
        Text("Simulator: not secure. The guard's key is a software key, not in the Secure Enclave.")
            .font(.footnote.bold())
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(Color.red)
    }
}
