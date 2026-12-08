import SwiftUI
import CryptoKit
import UniformTypeIdentifiers
import QRRoundsCore

/// The guards: the paired phones (rename, revoke), and every guard the log still names (export or
/// delete their entries: the rights of access and erasure, see docs/privacy-gdpr.md).
struct GuardsView: View {
    @EnvironmentObject private var model: StationModel
    let station: StationController
    @State private var renaming: RenameTarget?
    @State private var revoking: GuardRef?
    @State private var erasing: GuardRef?
    @State private var exportFile: ExportedFile?
    @State private var exporting = false
    @State private var problem: String?

    /// Guards the log names whose phone is no longer paired (revoked).
    private var formerGuards: [GuardRef] {
        station.log.guardRefs.filter { ref in !station.guards.contains { $0.id == ref.id } }
    }

    var body: some View {
        List {
            Section("Paired phones") {
                if station.guards.isEmpty {
                    HelpText("No phone yet: pair one on the Pair a phone screen.")
                }
                ForEach(station.guards, id: \.id) { record in
                    GuardRow(name: record.name, id: record.id,
                             connected: station.connectedGuards.contains { $0.id == record.id }, paired: true,
                             entries: station.entries(ofGuard: record.id).count) { action in
                        handle(action, for: GuardRef(record))
                    }
                }
            }
            Section("No longer paired, still in the log") {
                if formerGuards.isEmpty {
                    HelpText("None.")
                }
                ForEach(formerGuards, id: \.id) { ref in
                    GuardRow(name: ref.name, id: ref.id, connected: false, paired: false,
                             entries: station.entries(ofGuard: ref.id).count) { action in
                        handle(action, for: ref)
                    }
                }
            }
            Section {
                HelpText("A guard can ask for their data: Export gives their log entries with the evidence of their "
                    + "scans (JSON). Rename corrects their name everywhere. Delete entries erases them; the log "
                    + "keeps one line saying how many, without the name. Entries are deleted anyway after "
                    + "\(StationLog.retentionDays) days.")
            }
        }
        .navigationTitle("Guards")
        .sheet(item: $renaming) { target in
            RenameSheet(guardRef: target.guardRef)
        }
        .confirmationDialog("Revoke \(revoking?.name ?? "")'s phone?", isPresented: isSet($revoking)) {
            Button("Revoke", role: .destructive) {
                if let ref = revoking {
                    perform { try model.revoke(ref.id) }
                }
            }
        } message: {
            Text("It is disconnected at once and refused from now on. Its log entries stay. To use it again, pair "
                + "it again.")
        }
        .confirmationDialog("Delete every log entry about \(erasing?.name ?? "")?", isPresented: isSet($erasing)) {
            Button("Delete the entries", role: .destructive) {
                if let ref = erasing {
                    model.deleteEntries(of: ref.id)
                }
            }
        } message: {
            Text("Only when the guard asks for it. Their scans' evidence goes too, and this can't be undone. Export "
                + "the entries first if the guard wants a copy.")
        }
        .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json,
                      defaultFilename: "QR Rounds guard entries") { result in
            if case .failure(let error) = result {
                problem = error.localizedDescription
            }
            exportFile = nil
        }
        .problemAlert($problem)
    }

    private func handle(_ action: GuardRow.Action, for ref: GuardRef) {
        switch action {
        case .rename:
            renaming = RenameTarget(guardRef: ref)
        case .revoke:
            revoking = ref
        case .export:
            perform {
                exportFile = ExportedFile(data: try model.exportEntries(of: ref.id))
                exporting = true
            }
        case .delete:
            erasing = ref
        }
    }

    private func isSet(_ value: Binding<GuardRef?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            problem = sentence(for: error)
        }
    }
}

/// The guard whose name is being corrected (a sheet needs an identifiable item).
private struct RenameTarget: Identifiable {
    let guardRef: GuardRef

    var id: Data {
        guardRef.id
    }
}

/// One guard: name, key fingerprint, connected or not, and the actions.
private struct GuardRow: View {
    enum Action {
        case rename, revoke, export, delete
    }

    let name: String
    let id: Data
    let connected: Bool
    let paired: Bool
    let entries: Int
    let act: (Action) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "circle.fill")
                .foregroundStyle(connected ? Color.green : Color.secondary)
                .help(connected ? "Connected" : "Not connected")
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(fingerprint)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Text(entries == 1 ? "1 entry" : "\(entries) entries")
                .foregroundStyle(.secondary)
            Menu("Actions") {
                if paired {
                    Button("Rename…") {
                        act(.rename)
                    }
                }
                Button("Export the entries…") {
                    act(.export)
                }
                Button("Delete the entries…", role: .destructive) {
                    act(.delete)
                }
                if paired {
                    Divider()
                    Button("Revoke the phone…", role: .destructive) {
                        act(.revoke)
                    }
                }
            }
            .fixedSize()
        }
        .padding(.vertical, 2)
    }

    /// The phone's key fingerprint: the phone shows the same one.
    private var fingerprint: String {
        guard let key = try? P256.Signing.PublicKey(x963Representation: id) else {
            return "?"
        }
        return KeyFingerprint.text(for: key)
    }
}

/// Corrects a guard's name (right to rectification): everywhere in the log too.
private struct RenameSheet: View {
    @EnvironmentObject private var model: StationModel
    @Environment(\.dismiss) private var dismiss
    let guardRef: GuardRef
    @State private var name = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Correct the name of \(guardRef.name)")
                .font(.headline)
            TextField("Name", text: $name)
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try model.rename(guardRef.id, to: name)
                        dismiss()
                    } catch {
                        problem = sentence(for: error)
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            name = guardRef.name
        }
    }
}
