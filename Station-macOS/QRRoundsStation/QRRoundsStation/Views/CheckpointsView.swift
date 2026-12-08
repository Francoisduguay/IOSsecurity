import SwiftUI
import UniformTypeIdentifiers
import QRRoundsCore

/// The checkpoints: add one, show its QR code, give it a new code, delete it, and export every code
/// as a PDF to print.
struct CheckpointsView: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController
    @State private var selection: String?
    @State private var adding = false
    @State private var exporting = false
    @State private var pdf: ExportedFile?
    @State private var problem: String?

    var body: some View {
        HSplitView {
            List(station.checkpoints, id: \.id, selection: $selection) { checkpoint in
                VStack(alignment: .leading, spacing: 2) {
                    Text(checkpoint.name)
                    Text("\(checkpoint.id) · \(zoneSummary(checkpoint.zone))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .tag(checkpoint.id)
            }
            .frame(minWidth: 220, idealWidth: 260, maxWidth: 360)
            .overlay {
                if station.checkpoints.isEmpty {
                    ContentUnavailableView("No checkpoints", systemImage: "qrcode",
                                           description: Text("Add one, print its QR code and put it up on site."))
                }
            }

            Group {
                if let id = selection, let checkpoint = station.checkpoints.first(where: { $0.id == id }) {
                    CheckpointDetail(checkpoint: checkpoint, code: model.checkpointCode(id),
                                     roundIncludesIt: roundIncludes(id), problem: $problem)
                } else {
                    Text("Select a checkpoint to see its QR code.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Checkpoints")
        .toolbar {
            Button {
                adding = true
            } label: {
                Label("Add a checkpoint", systemImage: "plus")
            }
            Button {
                exportPDF()
            } label: {
                Label("Export the codes as a PDF", systemImage: "printer")
            }
            .disabled(station.checkpoints.isEmpty)
        }
        .sheet(isPresented: $adding) {
            AddCheckpointSheet()
        }
        .fileExporter(isPresented: $exporting, document: pdf, contentType: .pdf,
                      defaultFilename: "QR Rounds checkpoints") { result in
            if case .failure(let error) = result {
                problem = error.localizedDescription
            }
            pdf = nil
        }
        .problemAlert($problem)
    }

    private func roundIncludes(_ id: String) -> Bool {
        guard let round = station.round, round.isRunning else {
            return false
        }
        return round.checkpoints.contains { $0.id == id }
    }

    /// One page per checkpoint, each code signed by the station now.
    private func exportPDF() {
        var pages: [CheckpointsPDF.Page] = []
        for checkpoint in station.checkpoints {
            guard let code = model.checkpointCode(checkpoint.id) else {
                problem = "The code of \(checkpoint.name) could not be made."
                return
            }
            pages.append(CheckpointsPDF.Page(checkpoint: checkpoint, code: code))
        }
        guard let data = CheckpointsPDF.make(pages: pages, stationFingerprint: station.fingerprint) else {
            problem = "The PDF could not be made."
            return
        }
        pdf = ExportedFile(data: data)
        exporting = true
    }
}

func zoneSummary(_ zone: CheckpointZone?) -> String {
    guard let zone else {
        return "no zone"
    }
    return "zone \(Int(zone.radiusMeters)) m"
}

/// One checkpoint: its QR code, a new code, delete.
private struct CheckpointDetail: View {
    @EnvironmentObject private var model: StationModel
    let checkpoint: Checkpoint
    let code: String?
    let roundIncludesIt: Bool
    @Binding var problem: String?
    @State private var confirmingNewCode = false
    @State private var confirmingDelete = false

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                Text(checkpoint.name)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text("Checkpoint \(checkpoint.id)")
                    .foregroundStyle(.secondary)
                if let code {
                    QRCodeView(text: code)
                        .frame(width: 260, height: 260)
                    #if DEBUG
                    DebugCodeText(code: code)
                    #endif
                } else {
                    Text("Its code could not be made.")
                        .foregroundStyle(.red)
                }
                if let zone = checkpoint.zone {
                    Text("Zone: \(Int(zone.radiusMeters)) m around \(degrees(zone.latitude)), "
                        + "\(degrees(zone.longitude)). The phone reads its position once at each scan.")
                        .multilineTextAlignment(.center)
                } else {
                    Text("No zone: the phone's position is recorded with each scan but not checked, so a photo of "
                        + "its code would work anywhere.")
                        .multilineTextAlignment(.center)
                }
                HStack {
                    Button("New QR code…") {
                        confirmingNewCode = true
                    }
                    Button("Delete…", role: .destructive) {
                        confirmingDelete = true
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("Give \(checkpoint.name) a new QR code?", isPresented: $confirmingNewCode) {
            Button("New QR code") {
                perform { try model.regenerateCheckpoint(checkpoint.id) }
            }
        } message: {
            Text("Every older code of this checkpoint stops working at once: print the new one and replace it "
                + "on site.")
        }
        .confirmationDialog("Delete \(checkpoint.name)?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                perform { try model.removeCheckpoint(checkpoint.id) }
            }
        } message: {
            Text(roundIncludesIt
                ? "The running round includes it: the round can no longer be completed. Its codes stop working "
                    + "at once; the log keeps its past scans."
                : "Its codes stop working at once. The log keeps its past scans.")
        }
    }

    private func degrees(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(5)))
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            problem = sentence(for: error)
        }
    }
}

/// The form to add a checkpoint. The zone is typed: Core reads "48.8566" or "48,8566" and checks it.
private struct AddCheckpointSheet: View {
    @EnvironmentObject private var model: StationModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var hasZone = false
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var radius = "30"
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("Name", text: $name, prompt: Text("Main entrance"))
                Toggle("Check the phone's position at this checkpoint", isOn: $hasZone)
                if hasZone {
                    TextField("Latitude", text: $latitude, prompt: Text("48.8566"))
                    TextField("Longitude", text: $longitude, prompt: Text("2.3522"))
                    TextField("Radius in meters", text: $radius, prompt: Text("5 to 5000"))
                    HelpText("Read the position in a map app, standing at the checkpoint. A scan is refused if "
                        + "the phone is farther than the radius (plus its GPS accuracy, up to 50 m).")
                } else {
                    HelpText("Without a zone, the phone's position is only recorded with each scan, not checked.")
                }
                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Add") {
                    add()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(width: 460)
    }

    private func add() {
        do {
            let zone = hasZone
                ? try CheckpointZone(latitudeText: latitude, longitudeText: longitude, radiusText: radius)
                : nil
            try model.addCheckpoint(name: name, zone: zone)
            dismiss()
        } catch {
            problem = sentence(for: error)
        }
    }
}
