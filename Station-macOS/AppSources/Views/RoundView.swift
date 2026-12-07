import SwiftUI
import QRRoundsCore

/// The round: start one (checkpoints and a time limit), follow it, stop it. Core ends it when every
/// checkpoint is visited, or when the time limit passes (then an alert lists the ones not visited).
struct RoundView: View {
    let station: StationController

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let round = station.round, round.isRunning {
                    RunningRound(station: station, round: round)
                } else {
                    if let round = station.round {
                        LastRound(round: round)
                    }
                    NewRoundForm(station: station)
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle("Round")
    }
}

private struct RunningRound: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController
    let round: Round
    @State private var confirmingStop = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Round \(round.number) is running")
                .font(.title2.bold())
            Text("Time limit \(round.deadline.formatted(date: .omitted, time: .shortened)), in \(Text(round.deadline, style: .timer)).")
                .monospacedDigit()
            Text("\(round.checkpoints.count - round.missed.count) of \(round.checkpoints.count) checkpoints visited.")
            CheckpointVisits(station: station, round: round)
            Button("Stop the round…", role: .destructive) {
                confirmingStop = true
            }
            .confirmationDialog("Stop round \(round.number)?", isPresented: $confirmingStop) {
                Button("Stop", role: .destructive) {
                    model.stopRound()
                }
            } message: {
                Text("The log records that you stopped it, and which checkpoints were not visited.")
            }
        }
    }
}

/// The last round, once it has ended.
private struct LastRound: View {
    let round: Round

    var body: some View {
        GroupBox("Last round") {
            VStack(alignment: .leading, spacing: 6) {
                Label(outcome, systemImage: round.missed.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(round.missed.isEmpty ? Color.green : Color.red)
                if let ended = round.endedAt {
                    Text("Ended \(ended.formatted(date: .abbreviated, time: .shortened)).")
                }
                if !round.missed.isEmpty {
                    Text("Not visited: " + round.missed.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ") + ".")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var outcome: String {
        switch round.outcome {
        case .completed:
            return "Round \(round.number) was completed: every checkpoint was visited in time."
        case .timeUp:
            return "Round \(round.number) reached its time limit."
        case .stopped:
            return "Round \(round.number) was stopped."
        case nil:
            return "Round \(round.number)."
        }
    }
}

/// Each checkpoint of the round: visited (when, by whom) or not yet.
private struct CheckpointVisits: View {
    let station: StationController
    let round: Round

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(round.checkpoints, id: \.id) { checkpoint in
                if let visit = round.visit(of: checkpoint.id) {
                    Label("\(checkpoint.name) [\(checkpoint.id)]: \(visit.time.formatted(date: .omitted, time: .shortened)), \(visitor(visit))",
                          systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("\(checkpoint.name) [\(checkpoint.id)]: not yet", systemImage: "circle")
                }
            }
        }
    }

    private func visitor(_ visit: RoundVisit) -> String {
        guard let id = visit.guardID else {
            return "by a guard whose entries were deleted"
        }
        return "by " + (station.guardName(id: id) ?? "a guard no longer in the log")
    }
}

/// Choose the checkpoints and the time limit.
private struct NewRoundForm: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController
    @State private var chosen: Set<String> = []
    @State private var minutes = 60
    @State private var problem: String?

    var body: some View {
        GroupBox("New round") {
            VStack(alignment: .leading, spacing: 10) {
                if station.checkpoints.isEmpty {
                    HelpText("Add checkpoints first, on the Checkpoints screen.")
                }
                ForEach(station.checkpoints, id: \.id) { checkpoint in
                    Toggle("\(checkpoint.name) [\(checkpoint.id)]", isOn: isChosen(checkpoint.id))
                }
                Stepper {
                    Text("Time limit: \(Self.duration(minutes: minutes))")
                } onIncrement: {
                    minutes = min(1_440, minutes + Self.step(from: minutes))
                } onDecrement: {
                    minutes = max(1, minutes - Self.step(from: minutes - 1))
                }
                HelpText("Every chosen checkpoint must be scanned by a paired phone before the time limit. Any "
                    + "paired guard's scan counts.")
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
                Button("Start the round") {
                    start()
                }
                .disabled(chosen.isEmpty)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func isChosen(_ id: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(id) }, set: { isOn in
            if isOn {
                chosen.insert(id)
            } else {
                chosen.remove(id)
            }
        })
    }

    private func start() {
        // In the order of the checkpoint list. A checkpoint deleted meanwhile is refused by Core.
        let ids = station.checkpoints.map(\.id).filter(chosen.contains)
        do {
            try model.startRound(checkpointIDs: ids, minutes: minutes)
            problem = nil
            chosen = []
        } catch {
            problem = sentence(for: error)
        }
    }

    /// 1-minute steps up to 10 minutes, then 5 up to an hour, then 15.
    static func step(from minutes: Int) -> Int {
        minutes < 10 ? 1 : minutes < 60 ? 5 : 15
    }

    static func duration(minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}
