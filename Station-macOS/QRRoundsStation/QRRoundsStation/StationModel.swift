import Foundation
import Combine
import CryptoKit
import os
import QRRoundsCore

/// The station app's state, for the screens.
///
/// Every security decision is made by `StationController` (Core, unit-tested): this class only
/// connects it to the network (`StationServer`), the Keychain (`StationKeys`), the disk
/// (`BackupStore`), the notifications (`Notifier`) and SwiftUI.
@MainActor
final class StationModel: ObservableObject {
    /// Why the station did not start, and what the supervisor can do about it.
    enum StartupProblem {
        /// The backup file exists but can't be read: it is never overwritten.
        case unreadableBackup(BackupError)
        /// A backup exists but the keys are gone (or only one is left).
        case missingKeys
        /// The keys exist but the backup file is gone (deleted or moved).
        case missingBackup
        case keychain(KeychainError)
        case other(String)

        var message: String {
            switch self {
            case .unreadableBackup(let error):
                return error.description
            case .missingKeys:
                return StationKeysError.missingKeys.description
            case .missingBackup:
                return StationKeysError.missingBackup.description
            case .keychain(let error):
                return error.description
            case .other(let text):
                return text
            }
        }

        /// The supervisor may put the old file aside and start a new, empty station.
        var canStartFresh: Bool {
            switch self {
            case .unreadableBackup, .missingKeys, .missingBackup:
                return true
            case .keychain, .other:
                return false
            }
        }
    }

    enum Phase {
        case starting
        case running
        case problem(StartupProblem)
    }

    @Published private(set) var phase = Phase.starting
    /// The whole station (Core). Nil until it has started.
    @Published private(set) var station: StationController?
    @Published private(set) var networkStatus = "Starting…"
    @Published private(set) var lastSaved: Date?
    @Published private(set) var saveError: String?
    /// The pairing code on screen, only while the pairing screen is open.
    @Published private(set) var pairingCode: PairingCode?

    private var store: BackupStore?
    private let server = StationServer()
    private let notifier = Notifier()
    private var tickTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "QRRoundsStation", category: "station")

    /// The backup file, in the app's sandbox container (Application Support).
    private static func backupURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("QRRounds", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("station.qrrbackup")
    }

    // MARK: Start

    /// Loads the keys and the backup, then starts the network. Any doubt stops here, with the reason.
    func start() {
        guard case .starting = phase else {
            return
        }
        do {
            let url = try Self.backupURL()
            let keys = try StationKeys.loadOrCreate(
                backupFileExists: FileManager.default.fileExists(atPath: url.path))
            var store = BackupStore(url: url, key: keys.backupKey)
            let backup: StationBackup?
            do {
                backup = try store.load()
            } catch {
                // Kept in its "unreadable" state: "Start a new station" puts that file aside.
                self.store = store
                throw error
            }
            self.store = store
            try run(keys: keys, backup: backup)
        } catch let error as BackupError {
            phase = .problem(.unreadableBackup(error))
        } catch StationKeysError.missingKeys {
            phase = .problem(.missingKeys)
        } catch StationKeysError.missingBackup {
            phase = .problem(.missingBackup)
        } catch let error as KeychainError {
            logger.error("Keychain: \(error.description, privacy: .private)")
            phase = .problem(.keychain(error))
        } catch {
            phase = .problem(.other(String(describing: error)))
        }
    }

    private func run(keys: StationKeys, backup: StationBackup?) throws {
        let serviceName = StationController.serviceName(for: keys.signingKey.publicKey)
        station = try StationController(stationKey: keys.signingKey, serviceName: serviceName, backup: backup)
        save()
        server.onEvent = { [weak self] event in
            self?.handle(event)
        }
        try server.start(serviceName: serviceName)
        notifier.start()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.tick()
            }
        }
        phase = .running
    }

    /// "Start a new station": the old backup file is kept next to the new one under another name
    /// (nothing is deleted), and the station starts empty. With missing keys, new keys are made:
    /// every phone must pair again.
    func startFresh() {
        guard case .problem(let problem) = phase, problem.canStartFresh else {
            return
        }
        do {
            let url = try Self.backupURL()
            switch problem {
            case .unreadableBackup:
                guard var store else {
                    throw BackupError.refusingToOverwrite
                }
                _ = try store.setAsideUnreadableFile(now: Date())
                self.store = store
                let keys = try StationKeys.loadOrCreate(backupFileExists: false, allowMissingBackup: true)
                try run(keys: keys, backup: nil)
            case .missingKeys:
                if FileManager.default.fileExists(atPath: url.path) {
                    let aside = url.deletingLastPathComponent()
                        .appendingPathComponent("station-keys-missing-\(Int(Date().timeIntervalSince1970)).qrrbackup")
                    try FileManager.default.moveItem(at: url, to: aside)
                }
                try StationKeys.deleteAll()
                let keys = try StationKeys.loadOrCreate(backupFileExists: false)
                var store = BackupStore(url: url, key: keys.backupKey)
                _ = try store.load()
                self.store = store
                try run(keys: keys, backup: nil)
            case .missingBackup:
                // The same keys, an empty station: the guards must pair their phones again.
                let keys = try StationKeys.loadOrCreate(backupFileExists: false, allowMissingBackup: true)
                var store = BackupStore(url: url, key: keys.backupKey)
                _ = try store.load()
                self.store = store
                try run(keys: keys, backup: nil)
            case .keychain, .other:
                return
            }
        } catch {
            phase = .problem(.other(String(describing: error)))
        }
    }

    // MARK: Network and timer

    private func handle(_ event: StationServer.Event) {
        switch event {
        case .opened(let id):
            update { $0.connectionOpened(id) }
        case let .received(bytes, id):
            update { $0.received(bytes, on: id) }
        case .closed(let id):
            update { $0.connectionClosed(id) }
        case .status(let text):
            networkStatus = text
        }
    }

    private func tick() {
        update { $0.tick() }
        if station?.hasUnsavedChanges == true {
            save()
        }
    }

    /// Runs one controller call, does what it returns on the network, then shows the new alerts as
    /// notifications and refreshes the pairing code if it is on screen.
    ///
    /// An accepted scan is saved before its answer leaves: a scan the phone shows as accepted is
    /// already on disk, with its evidence. If that save fails, no answer leaves (the connections are
    /// closed instead): the phone reconnects and the guard scans again, and the station shows why.
    private func update(_ change: (inout StationController) -> [NetworkCommand]) {
        guard var current = station else {
            return
        }
        var commands = change(&current)
        let notifications = current.takeNotifications()
        if pairingCode != nil {
            pairingCode = current.pairingCode()
        }
        station = current
        if current.hasUnsavedScans, !save() {
            commands = NetworkCommand.withoutAnswers(commands)
        }
        server.execute(commands)
        for alert in notifications {
            notifier.post(alert)
        }
    }

    /// For the supervisor's actions: saved at once, before the phone hears about them (an approved
    /// phone is on disk before it is told it is paired).
    private func act(_ change: (inout StationController) throws -> [NetworkCommand]) throws {
        guard var current = station else {
            return
        }
        let commands = try change(&current)
        station = current
        save()
        server.execute(commands)
    }

    /// Encrypts and writes the backup (atomic write). A failure is shown, and tried again next second.
    @discardableResult
    private func save() -> Bool {
        guard let store, let backup = station?.backup else {
            return false
        }
        do {
            try store.save(backup)
            station?.markSaved()
            lastSaved = Date()
            saveError = nil
            return true
        } catch {
            saveError = String(describing: error)
            logger.error("Backup not saved: \(String(describing: error), privacy: .private)")
            return false
        }
    }

    // MARK: Pairing

    func openPairing() {
        pairingCode = station?.pairingCode()
    }

    /// The pairing screen was closed: its code stops working at once.
    func closePairing() {
        station?.closePairing()
        pairingCode = nil
    }

    func approve(_ pairing: PendingPairing) {
        try? act { $0.approvePairing(on: pairing.id) }
    }

    func reject(_ pairing: PendingPairing) {
        try? act { $0.rejectPairing(on: pairing.id) }
    }

    // MARK: Guards

    func revoke(_ guardID: Data) throws {
        try act { try $0.revokeGuard(id: guardID) }
    }

    func rename(_ guardID: Data, to name: String) throws {
        try act { station in
            try station.renameGuard(id: guardID, to: name)
            return []
        }
    }

    func exportEntries(of guardID: Data) throws -> Data {
        guard let station else {
            return Data()
        }
        return try station.exportEntries(ofGuard: guardID)
    }

    func deleteEntries(of guardID: Data) {
        try? act { station in
            station.deleteEntries(ofGuard: guardID)
            return []
        }
    }

    // MARK: Checkpoints

    func addCheckpoint(name: String, zone: CheckpointZone?) throws {
        try act { station in
            try station.addCheckpoint(name: name, zone: zone)
            return []
        }
    }

    func regenerateCheckpoint(_ id: String) throws {
        try act { station in
            try station.regenerateCheckpoint(id: id)
            return []
        }
    }

    func removeCheckpoint(_ id: String) throws {
        try act { station in
            try station.removeCheckpoint(id: id)
            return []
        }
    }

    func checkpointCode(_ id: String) -> String? {
        try? station?.checkpointCode(id: id)
    }

    // MARK: Rounds and alerts

    func startRound(checkpointIDs: [String], minutes: Int) throws {
        try act { station in
            try station.startRound(checkpointIDs: checkpointIDs, duration: TimeInterval(minutes * 60))
            return []
        }
    }

    func stopRound() {
        try? act { station in
            station.stopRound()
            return []
        }
    }

    func dismissAlert(_ id: Int) {
        station?.dismissAlert(id: id)
    }

    func dismissAllAlerts() {
        station?.dismissAllAlerts()
    }

    /// Checks again the evidence of an accepted scan (the guard's and the station's signatures).
    func checkEvidence(of entry: LogEntry) -> String {
        guard let station else {
            return ""
        }
        do {
            let checked = try station.checkEvidence(of: entry)
            return "The evidence is valid: signed by the guard's phone, for \(checked.checkpoint.name) "
                + "[\(checked.checkpoint.id)], scan number \(checked.report.counter)."
        } catch let error as EvidenceError {
            return "The evidence is NOT valid. " + error.description
        } catch {
            return "The evidence is NOT valid."
        }
    }

    /// Checks every accepted scan in the log: how many are valid, and the numbers of the others.
    func checkAllEvidence() -> String {
        guard let station else {
            return ""
        }
        var valid = 0
        var invalid: [Int] = []
        for entry in station.log.entries {
            guard case .scanAccepted = entry.event else {
                continue
            }
            if (try? station.checkEvidence(of: entry)) != nil {
                valid += 1
            } else {
                invalid.append(entry.id)
            }
        }
        if invalid.isEmpty {
            return "All \(valid) accepted scans in the log have valid evidence."
        }
        return "\(valid) valid; NOT valid: entries " + invalid.map(String.init).joined(separator: ", ") + "."
    }
}
