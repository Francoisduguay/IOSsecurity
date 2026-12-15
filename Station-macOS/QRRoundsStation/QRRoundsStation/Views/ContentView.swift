import SwiftUI
import QRRoundsCore

/// The window: the startup problem if there is one, otherwise the sections of the station.
struct ContentView: View {
    @EnvironmentObject private var model: StationModel

    var body: some View {
        switch model.phase {
        case .starting:
            ProgressView("Starting the station…")
        case .problem(let problem):
            StartupProblemView(problem: problem)
        case .running:
            StationSplitView()
        }
    }
}

enum StationSection: String, CaseIterable, Identifiable {
    case round, log, alerts, checkpoints, pairing, guards, station

    var id: Self {
        self
    }

    var title: String {
        switch self {
        case .round: return "Round"
        case .log: return "Log"
        case .alerts: return "Alerts"
        case .checkpoints: return "Checkpoints"
        case .pairing: return "Pair a phone"
        case .guards: return "Guards"
        case .station: return "Station"
        }
    }

    var icon: String {
        switch self {
        case .round: return "figure.walk"
        case .log: return "list.bullet.rectangle"
        case .alerts: return "exclamationmark.triangle"
        case .checkpoints: return "qrcode"
        case .pairing: return "iphone.radiowaves.left.and.right"
        case .guards: return "person.2"
        case .station: return "desktopcomputer"
        }
    }
}

struct StationSplitView: View {
    @EnvironmentObject private var model: StationModel
    @State private var section: StationSection? = .round

    var body: some View {
        NavigationSplitView {
            List(StationSection.allCases, selection: $section) { item in
                Label(item.title, systemImage: item.icon)
                    .badge(badge(for: item))
                    .tag(item)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                if let pending = model.station?.pendingPairings.count, pending > 0, section != .pairing {
                    PendingPairingBanner(count: pending) {
                        section = .pairing
                    }
                }
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .onChange(of: section) { oldSection, newSection in
            // Leaving "Pair a phone" retires its code at once. Done here, when the supervisor picks
            // another screen, and not in the pairing screen's onDisappear (see PairingView).
            if oldSection == .pairing, newSection != .pairing {
                model.closePairing()
            }
        }
        .onDisappear {
            // The window was closed: no code stays valid with nobody looking at it.
            model.closePairing()
        }
    }

    /// Each screen gets the station's current state; it calls the model for every action.
    @ViewBuilder
    private var detail: some View {
        if let station = model.station {
            switch section ?? .round {
            case .round:
                RoundView(station: station)
            case .log:
                LogView(station: station)
            case .alerts:
                AlertsView(station: station)
            case .checkpoints:
                CheckpointsView(station: station)
            case .pairing:
                PairingView(station: station)
            case .guards:
                GuardsView(station: station)
            case .station:
                StationInfoView(station: station)
            }
        }
    }

    private func badge(for item: StationSection) -> Int {
        switch item {
        case .pairing:
            return model.station?.pendingPairings.count ?? 0
        case .alerts:
            return model.station?.alerts.count ?? 0
        default:
            return 0
        }
    }
}

/// A pairing waits for the supervisor, whatever screen is open.
private struct PendingPairingBanner: View {
    let count: Int
    let open: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "iphone")
            Text(count == 1 ? "A phone is waiting for your approval." : "\(count) phones are waiting for your approval.")
            Spacer()
            Button("Show", action: open)
        }
        .padding(10)
        .background(.yellow.opacity(0.25))
    }
}

/// Why the station did not start. Nothing was overwritten or deleted.
struct StartupProblemView: View {
    @EnvironmentObject private var model: StationModel
    let problem: StationModel.StartupProblem
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("The station did not start", systemImage: "exclamationmark.octagon.fill")
                .font(.title)
                .foregroundStyle(.red)
            Text(problem.message)
                .textSelection(.enabled)
            Text("Nothing was overwritten or deleted. See Station-macOS/SETUP.md, section Troubleshooting.")
                .foregroundStyle(.secondary)
            if problem.canStartFresh {
                Button("Start a new, empty station…") {
                    confirming = true
                }
                .confirmationDialog("Start a new, empty station?", isPresented: $confirming) {
                    Button("Start a new station", role: .destructive) {
                        model.startFresh()
                    }
                } message: {
                    Text("The old backup file is kept next to the new one, under another name. The log, the "
                        + "checkpoints and the paired phones start empty: print the checkpoint codes again and "
                        + "pair every phone again.")
                }
            }
        }
        .padding(32)
        .frame(maxWidth: 680)
    }
}
