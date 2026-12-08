import SwiftUI
import QRRoundsCore

/// The round log, newest first: time, guard, checkpoint, accepted or refused with the reason, and
/// the warnings. Refusals and failures are in red. An accepted scan's evidence (the guard's
/// signature and the station's checkpoint code) can be checked again here.
struct LogView: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController
    @State private var selection: LogEntry.ID?
    @State private var search = ""
    /// The selected scan's evidence check.
    @State private var evidence: String?
    /// The result of checking every accepted scan.
    @State private var allEvidence: String?

    private var rows: [LogEntry] {
        let newestFirst = Array(station.log.entries.reversed())
        guard !search.isEmpty else {
            return newestFirst
        }
        return newestFirst.filter { $0.event.text.localizedCaseInsensitiveContains(search) }
    }

    private var selected: LogEntry? {
        guard let selection else {
            return nil
        }
        return station.log.entries.first { $0.id == selection }
    }

    var body: some View {
        VStack(spacing: 0) {
            Table(rows, selection: $selection) {
                TableColumn("No.") { entry in
                    Text("\(entry.id)")
                        .monospacedDigit()
                }
                .width(min: 40, ideal: 56, max: 80)
                TableColumn("Time") { entry in
                    Text(entry.time.formatted(date: .numeric, time: .standard))
                        .monospacedDigit()
                }
                .width(min: 120, ideal: 160, max: 200)
                TableColumn("What happened") { entry in
                    Text(entry.event.text)
                        .foregroundStyle(entry.event.isProblem ? Color.red : Color.primary)
                        .help(entry.event.text)
                }
            }
            if selected != nil || allEvidence != nil {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if let entry = selected {
                        Text(entry.event.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let evidence {
                        Text(evidence)
                            .foregroundStyle(evidence.hasPrefix("The evidence is valid") ? Color.green : Color.red)
                    }
                    if let allEvidence {
                        Text(allEvidence)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .searchable(text: $search, prompt: "Search the log")
        .navigationTitle("Log")
        .toolbar {
            Button("Check this scan's evidence") {
                if let entry = selected {
                    evidence = model.checkEvidence(of: entry)
                }
            }
            .disabled(!isAcceptedScan(selected))
            Button("Check all the evidence") {
                allEvidence = model.checkAllEvidence()
            }
        }
        .onChange(of: selection) {
            evidence = nil
        }
    }

    private func isAcceptedScan(_ entry: LogEntry?) -> Bool {
        guard let entry, case .scanAccepted = entry.event else {
            return false
        }
        return true
    }
}
