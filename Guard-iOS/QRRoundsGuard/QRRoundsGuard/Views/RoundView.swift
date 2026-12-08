import CoreLocation
import SwiftUI
import QRRoundsCore

/// The round: the connection to the station, "Scan checkpoint", and the last scan's result. One scan
/// at a time: the button only works when the station has sent its challenge.
struct RoundView: View {
    @ObservedObject var model: GuardModel
    @ObservedObject private var location: LocationReader
    let snapshot: GuardEngine.Snapshot

    init(model: GuardModel, snapshot: GuardEngine.Snapshot) {
        self.model = model
        self.snapshot = snapshot
        location = model.location
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    connectionSection
                    Button {
                        model.scanCheckpointTapped()
                    } label: {
                        Label("Scan checkpoint", systemImage: "qrcode.viewfinder")
                            .font(.title2.bold())
                            .frame(maxWidth: .infinity, minHeight: 64)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(snapshot.status != .ready)
                    if case let .scanning(checkpoint) = snapshot.status {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("\(checkpoint): reading the position, then Face ID, then the station's answer…")
                        }
                    }
                    if let outcome = snapshot.lastOutcome {
                        OutcomeCard(outcome: outcome)
                    }
                    if let notice = model.notice {
                        ProblemText(notice)
                    }
                    hints
                }
                .padding()
            }
            .navigationTitle(snapshot.pairing?.guardName ?? "Round")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        model.sheet = .settings
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Settings")
                }
            }
        }
    }

    // MARK: Connection

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot.pairing?.serviceName ?? "Station")
                .font(.headline)
            switch snapshot.status {
            case .connecting:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Connecting… Face ID will be asked.")
                }
            case .ready:
                Label("Connected", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .scanning:
                Label("Connected, scan on its way", systemImage: "arrow.up.circle.fill")
                    .foregroundStyle(.green)
            case let .disconnected(retryAt):
                Label("Not connected", systemImage: "wifi.exclamationmark")
                    .foregroundStyle(.orange)
                if let retryAt {
                    Text("Next try at \(retryAt.formatted(date: .omitted, time: .standard)).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("Connect now") {
                    model.connect()
                }
                .buttonStyle(.bordered)
            default:
                EmptyView()
            }
            if let problem = snapshot.problem {
                ProblemText(problem)
                if problem == LinkError.guardSigningFailed.description {
                    HelpText("If Face ID keeps failing although you look at the iPhone: Face ID may have been "
                        + "set up again since pairing, and that disables this iPhone's key for good. Unpair it "
                        + "in Settings, then pair again with the supervisor.")
                }
            }
        }
    }

    // MARK: Hints

    @ViewBuilder
    private var hints: some View {
        if snapshot.localNetworkDenied {
            ProblemText("Local network access is off for QR Rounds, so the station can't be reached. Turn it on "
                + "in Settings › Privacy & Security › Local Network.")
        }
        if model.consentGiven, location.authorization == .denied || location.authorization == .restricted {
            HelpText("Location is off for QR Rounds: checkpoints with a zone will be refused. You can turn it "
                + "on in Settings › QR Rounds › Location (\"While Using the App\").")
        } else if model.consentGiven, location.isAllowed, location.preciseLocationOff {
            HelpText("Precise Location is off for QR Rounds: zones can't be checked. Turn it on in Settings › "
                + "QR Rounds › Location.")
        }
    }
}
