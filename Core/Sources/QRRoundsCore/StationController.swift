import Foundation
import CryptoKit

/// What the station app must do on the network after calling `StationController`.
public enum NetworkCommand: Equatable {
    /// Write these bytes to this connection (one complete frame).
    case send(Data, to: ConnectionID)
    /// Close this connection, after the bytes already sent on it.
    case close(ConnectionID)
}

extension NetworkCommand {
    /// The same commands with every send replaced by a close of its connection. When the station
    /// can't save an accepted scan, the app runs these instead: the phone is never told "accepted"
    /// for a scan that isn't on disk (fail secure). It reconnects, and the guard scans again.
    public static func withoutAnswers(_ commands: [NetworkCommand]) -> [NetworkCommand] {
        var closed = Set<ConnectionID>()
        return commands.compactMap { command in
            let id: ConnectionID
            switch command {
            case let .send(_, to: connection), let .close(connection):
                id = connection
            }
            return closed.insert(id).inserted ? .close(id) : nil
        }
    }
}

/// A pairing waiting for the supervisor: show the guard's name and the comparison code, with
/// Approve and Reject.
public struct PendingPairing: Equatable, Identifiable, Sendable {
    /// The connection: pass it to `approvePairing(on:)` or `rejectPairing(on:)`.
    public let id: ConnectionID
    public let guardName: String
    public let comparisonCode: String
    public let since: Date

    /// After this, the pairing is refused (2 minutes).
    public var deadline: Date {
        since.addingTimeInterval(StationLink.approvalTimeout)
    }
}

/// One guard's data, exported for them (right of access): their log entries, with the evidence of
/// their scans, and the two public keys needed to check it.
public struct GuardExport: Codable, Equatable {
    /// The station's public key (X9.63), which signed the checkpoint codes.
    public let stationKey: Data
    /// The guard's phone's public key (X9.63), which signed the scans.
    public let guardKey: Data
    public let exportedAt: Date
    public let entries: [LogEntry]
}

/// The whole station without its screens and its network: the secure link, the round log, the
/// alerts, the current round and the backup. The Mac app shows its state, calls it for every network
/// event and every click, and does what it returns. All of it is unit-tested in Core: the app only
/// draws, and moves bytes.
public struct StationController {
    /// Alerts kept in the app, newest first. Older ones are still in the log.
    public static let maxAlerts = 100
    /// At most one system notification per category of alert in this many seconds (the alerts
    /// themselves all stay in the app).
    public static let notificationInterval: TimeInterval = 60
    /// Refused connections logged one by one per minute, at most. The others are counted, so that
    /// someone flooding the station can't fill the log (denial of service).
    public static let refusalsLoggedPerMinute = 5

    private var link: StationLink
    public private(set) var log: StationLog
    /// The current round, or the last one (ended) until a new one starts.
    public private(set) var round: Round?
    /// Newest first.
    public private(set) var alerts: [StationAlert] = []
    public private(set) var pendingPairings: [PendingPairing] = []
    /// True when something changed since the last `markSaved()`: save `backup`.
    public private(set) var hasUnsavedChanges = false
    /// True when a scan was accepted since the last `markSaved()`. Then the app saves `backup` before
    /// it runs the commands: a scan the phone is told is accepted is already on disk, with its
    /// evidence (repudiation). Other changes can wait for the next second's save.
    public private(set) var hasUnsavedScans = false
    /// Connections refused since the station started (the log counts the extra ones per minute).
    public private(set) var refusedConnections = 0
    private var lastRetention: Date
    private var nextAlertID = 1
    private var unnotified: [StationAlert] = []
    private var lastNotified: [StationAlert.Category: Date] = [:]
    private var refusalWindow: (start: Date, logged: Int, notLogged: Int)?
    private let now: () -> Date

    /// Starts the station, from its backup if there is one. Applies the retention at once.
    /// Throws `PairingCodeError.invalidServiceName`.
    public init(stationKey: P256.Signing.PrivateKey, serviceName: String, backup: StationBackup? = nil,
                now: @escaping () -> Date = Date.init) throws {
        link = try StationLink(stationKey: stationKey, serviceName: serviceName,
                               checkpoints: backup?.checkpoints ?? CheckpointRegistry(),
                               guards: backup?.guards ?? PairedGuards(), lastCounters: backup?.lastCounters ?? [:],
                               now: now)
        log = backup?.log ?? StationLog()
        round = backup?.round
        self.now = now
        lastRetention = now()
        append(.stationStarted)
        applyRetention(at: lastRetention)
    }

    /// The station's Bonjour name, from its key: "QR Rounds 1A2B". Two stations on one network get
    /// different names (almost always: 1 chance in 65,536 that two share one). A phone that finds the
    /// wrong one is refused by the handshake, which checks the whole key.
    public static func serviceName(for stationKey: P256.Signing.PublicKey) -> String {
        "QR Rounds " + KeyFingerprint.short(for: stationKey)
    }

    // MARK: State for the screens

    public var serviceName: String {
        link.serviceName
    }

    public var stationPublicKey: P256.Signing.PublicKey {
        link.stationPublicKey
    }

    /// The station key's fingerprint, to compare with the one the phones show.
    public var fingerprint: String {
        KeyFingerprint.text(for: link.stationPublicKey)
    }

    public var checkpoints: [Checkpoint] {
        link.checkpoints.checkpoints
    }

    public var guards: [GuardRecord] {
        link.guards.all
    }

    public var connectedGuards: [GuardRecord] {
        link.connectedGuards
    }

    public var openConnections: Int {
        link.openConnections
    }

    /// What to save now.
    public var backup: StationBackup {
        StationBackup(checkpoints: link.checkpoints, guards: link.guards, lastCounters: link.lastCounters, log: log,
                      round: round)
    }

    /// `backup` was saved.
    public mutating func markSaved() {
        hasUnsavedChanges = false
        hasUnsavedScans = false
    }

    // MARK: Network

    public mutating func connectionOpened(_ id: ConnectionID) -> [NetworkCommand] {
        apply(link.connectionOpened(id))
    }

    /// The network connection ended (the phone left, or the app closed it).
    public mutating func connectionClosed(_ id: ConnectionID) -> [NetworkCommand] {
        removePendingPairing(id)
        return apply(link.connectionClosed(id))
    }

    public mutating func received(_ bytes: Data, on id: ConnectionID) -> [NetworkCommand] {
        apply(link.received(bytes, on: id))
    }

    /// Call it every second: handshake and approval time limits, the round's time limit, the count
    /// of refused connections, and the daily retention.
    public mutating func tick() -> [NetworkCommand] {
        let commands = apply(link.tick())
        let time = now()
        if let current = round, current.isRunning, time > current.deadline {
            endRound(.timeUp)
        }
        closeRefusalWindow(at: time)
        if time.timeIntervalSince(lastRetention) >= 86_400 {
            applyRetention(at: time)
        }
        return commands
    }

    // MARK: Pairing and guards

    /// The pairing code to show while the pairing screen is open (a new one after every attempt, and
    /// every 5 minutes).
    public mutating func pairingCode() -> PairingCode {
        link.pairingCode()
    }

    /// The pairing screen was closed: its code stops working at once.
    public mutating func closePairing() {
        link.closePairing()
    }

    public mutating func approvePairing(on id: ConnectionID) -> [NetworkCommand] {
        let commands = apply(link.approvePairing(on: id))
        removePendingPairing(id)
        return commands
    }

    public mutating func rejectPairing(on id: ConnectionID) -> [NetworkCommand] {
        let commands = apply(link.rejectPairing(on: id))
        removePendingPairing(id)
        return commands
    }

    /// Revokes a guard's phone: removed from the list, disconnected at once, refused from now on.
    /// Its log entries stay. Throws `PairedGuardsError.unknownGuard`.
    public mutating func revokeGuard(id: Data) throws -> [NetworkCommand] {
        guard let record = link.guards.record(id: id) else {
            throw PairedGuardsError.unknownGuard
        }
        let actions = try link.revoke(guardID: id)
        append(.guardRevoked(GuardRef(record)))
        return apply(actions)
    }

    /// Corrects a guard's name, everywhere in the log too (right to rectification).
    /// Throws `PairedGuardsError.unknownGuard` or `.invalidName`.
    public mutating func renameGuard(id: Data, to name: String) throws {
        let renamed = try link.renameGuard(id: id, to: name)
        log.renameGuard(id: id, to: renamed.name)
        for index in alerts.indices {
            alerts[index] = alerts[index].renamingGuard(id, to: renamed.name)
        }
        append(.guardRenamed(GuardRef(renamed)))
    }

    /// A guard's name: from the paired phones, else from the log (a revoked phone). Nil once the
    /// guard's entries were deleted.
    public func guardName(id: Data) -> String? {
        link.guards.record(id: id)?.name ?? log.guardRefs.first { $0.id == id }?.name
    }

    /// The guard's log entries (right of access).
    public func entries(ofGuard id: Data) -> [LogEntry] {
        log.entries(ofGuard: id)
    }

    /// The guard's log entries as JSON, with the public keys that check their evidence.
    public func exportEntries(ofGuard id: Data) throws -> Data {
        let export = GuardExport(stationKey: link.stationPublicKey.x963Representation, guardKey: id,
                                 exportedAt: now(), entries: log.entries(ofGuard: id))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(export)
    }

    /// Deletes the guard's log entries (right to erasure), and their name from the alerts and the
    /// round's visits. The log keeps one line saying how many entries were deleted, without the name.
    @discardableResult
    public mutating func deleteEntries(ofGuard id: Data) -> Int {
        let count = log.removeEntries(ofGuard: id)
        round?.forgetGuard(id: id)
        alerts.removeAll { $0.guardID == id }
        unnotified.removeAll { $0.guardID == id }
        append(.guardEntriesDeleted(count: count))
        return count
    }

    // MARK: Checkpoints

    @discardableResult
    public mutating func addCheckpoint(name: String, zone: CheckpointZone? = nil) throws -> Checkpoint {
        let checkpoint = try link.checkpoints.add(name: name, zone: zone)
        append(.checkpointAdded(RoundCheckpoint(checkpoint)))
        return checkpoint
    }

    /// A new serial: print the new code, every older one stops working.
    @discardableResult
    public mutating func regenerateCheckpoint(id: String) throws -> Checkpoint {
        let checkpoint = try link.checkpoints.regenerate(id: id)
        append(.checkpointRegenerated(RoundCheckpoint(checkpoint)))
        return checkpoint
    }

    public mutating func removeCheckpoint(id: String) throws {
        guard let checkpoint = link.checkpoints.checkpoint(id: id) else {
            throw CheckpointRegistryError.unknownCheckpoint
        }
        try link.checkpoints.remove(id: id)
        append(.checkpointDeleted(RoundCheckpoint(checkpoint)))
    }

    /// The text to put in the checkpoint's QR code, signed by the station.
    public func checkpointCode(id: String) throws -> String {
        try link.checkpointCode(for: id)
    }

    // MARK: Rounds

    /// Starts a round: these checkpoints, before `duration` seconds (1 minute to 24 hours).
    /// Throws `RoundError`.
    public mutating func startRound(checkpointIDs: [String], duration: TimeInterval) throws {
        if let round, round.isRunning {
            throw RoundError.roundInProgress
        }
        let checkpoints = try checkpointIDs.map { id -> Checkpoint in
            guard let checkpoint = link.checkpoints.checkpoint(id: id) else {
                throw RoundError.unknownCheckpoint
            }
            return checkpoint
        }
        let started = try Round(number: (round?.number ?? 0) + 1, checkpoints: checkpoints, duration: duration,
                                now: now())
        round = started
        append(.roundStarted(number: started.number, checkpoints: started.checkpoints, deadline: started.deadline))
    }

    public mutating func stopRound() {
        endRound(.stopped)
    }

    // MARK: Alerts

    public mutating func dismissAlert(id: Int) {
        alerts.removeAll { $0.id == id }
    }

    public mutating func dismissAllAlerts() {
        alerts.removeAll()
    }

    /// The alerts to show now as system notifications: at most one per category a minute (the others
    /// are still in `alerts`). Their text is generic (see `StationAlert.title`).
    public mutating func takeNotifications() -> [StationAlert] {
        let time = now()
        var result: [StationAlert] = []
        for alert in unnotified {
            if let last = lastNotified[alert.category], time.timeIntervalSince(last) < Self.notificationInterval {
                continue
            }
            lastNotified[alert.category] = time
            result.append(alert)
        }
        unnotified.removeAll()
        return result
    }

    // MARK: Evidence

    /// Checks again the evidence of an accepted scan in the log (see `ScanEvidence`).
    /// Throws `EvidenceError`.
    public func checkEvidence(of entry: LogEntry) throws -> ScanEvidence.Checked {
        guard case let .scanAccepted(record) = entry.event else {
            throw EvidenceError.noEvidence
        }
        return try record.checkEvidence(stationKey: link.stationPublicKey)
    }

    // MARK: Steps

    /// Turns the link's actions into network commands, log entries and alerts.
    private mutating func apply(_ actions: [StationAction]) -> [NetworkCommand] {
        var commands: [NetworkCommand] = []
        for action in actions {
            switch action {
            case let .send(bytes, to: id):
                commands.append(.send(bytes, to: id))
            case let .close(id, _):
                removePendingPairing(id)
                commands.append(.close(id))
            case let .show(event):
                record(event)
            }
        }
        return commands
    }

    private mutating func record(_ event: StationEvent) {
        switch event {
        case let .pairingRequest(id, name, code):
            pendingPairings.append(PendingPairing(id: id, guardName: name, comparisonCode: code, since: now()))
        case .pairingCodeUsed:
            // The app shows the next code from `pairingCode()`.
            break
        case let .pairingFailed(id, reason):
            removePendingPairing(id)
            append(.pairingFailed(reason: reason.description))
            // The supervisor's own Reject needs no alert.
            if reason != .pairingRejected {
                raise(.pairingFailed(reason: reason.description))
            }
        case let .guardPaired(record):
            append(.guardPaired(GuardRef(record)))
        case let .guardConnected(record):
            append(.guardConnected(GuardRef(record)))
        case let .guardDisconnected(record, reason):
            append(.guardDisconnected(GuardRef(record), reason: reason.description))
            // A newer connection of the same phone, or the supervisor's own revocation: no alert.
            if round?.isRunning == true, reason != .replacedByNewConnection, reason != .guardRevoked {
                raise(.guardDisconnectedDuringRound(GuardRef(record), reason: reason.description))
            }
        case let .connectionRefused(_, reason):
            connectionRefused(reason)
        case let .scanChecked(record, verdict):
            scanChecked(verdict, from: record)
        }
    }

    private mutating func scanChecked(_ verdict: ScanVerdict, from record: GuardRecord) {
        let guardRef = GuardRef(record)
        switch verdict {
        case let .accepted(scan):
            var roundNumber: Int?
            if var current = round, current.recordScan(of: scan.checkpoint.id, by: record.id, at: now()) {
                roundNumber = current.number
                round = current
            }
            append(.scanAccepted(ScanRecord(guardRef: guardRef, checkpointID: scan.checkpoint.id,
                                            checkpointName: scan.checkpoint.name,
                                            warnings: scan.warnings.map(\.description), round: roundNumber,
                                            evidence: scan.signedScan)))
            hasUnsavedScans = true
            if let current = round, current.isRunning, current.missed.isEmpty {
                endRound(.completed)
            }
        case let .rejected(reason):
            append(.scanRefused(guardRef, reason: reason.description))
            raise(.refusedScan(guardRef, reason: reason.description))
        }
    }

    private mutating func endRound(_ outcome: RoundOutcome) {
        guard var current = round, current.isRunning else {
            return
        }
        current.end(outcome, at: now())
        round = current
        append(.roundEnded(number: current.number, outcome: outcome, missed: current.missed))
        if outcome == .timeUp, !current.missed.isEmpty {
            raise(.missedCheckpoints(round: current.number, checkpoints: current.missed))
        }
    }

    /// The first `refusalsLoggedPerMinute` refused connections of each minute are logged; the next
    /// ones are counted, and logged as one line when the minute ends.
    private mutating func connectionRefused(_ reason: LinkError) {
        refusedConnections += 1
        let time = now()
        closeRefusalWindow(at: time)
        var window = refusalWindow ?? (start: time, logged: 0, notLogged: 0)
        if window.logged < Self.refusalsLoggedPerMinute {
            window.logged += 1
            append(.connectionRefused(reason: reason.description))
        } else {
            window.notLogged += 1
        }
        refusalWindow = window
    }

    private mutating func closeRefusalWindow(at time: Date) {
        guard let window = refusalWindow, time.timeIntervalSince(window.start) >= 60 else {
            return
        }
        refusalWindow = nil
        if window.notLogged > 0 {
            append(.connectionsNotLogged(count: window.notLogged))
        }
    }

    /// Deletes the log entries older than the retention period, and a round that ended before it.
    private mutating func applyRetention(at time: Date) {
        lastRetention = time
        let cutoff = time.addingTimeInterval(-TimeInterval(StationLog.retentionDays) * 86_400)
        let count = log.removeEntries(before: cutoff)
        if let ended = round?.endedAt, ended < cutoff {
            round = nil
            hasUnsavedChanges = true
        }
        if count > 0 {
            append(.entriesExpired(count: count))
        }
    }

    private mutating func raise(_ kind: StationAlert.Kind) {
        let alert = StationAlert(id: nextAlertID, time: now(), kind: kind)
        nextAlertID += 1
        alerts.insert(alert, at: 0)
        if alerts.count > Self.maxAlerts {
            alerts.removeLast(alerts.count - Self.maxAlerts)
        }
        unnotified.append(alert)
    }

    private mutating func append(_ event: LogEvent) {
        log.append(event, at: now())
        hasUnsavedChanges = true
    }

    private mutating func removePendingPairing(_ id: ConnectionID) {
        pendingPairings.removeAll { $0.id == id }
    }
}

extension StationAlert {
    /// The same alert, with the guard `id` renamed.
    func renamingGuard(_ id: Data, to name: String) -> StationAlert {
        func renamed(_ guardRef: GuardRef) -> GuardRef {
            guardRef.id == id ? GuardRef(name: name, id: id) : guardRef
        }
        switch kind {
        case let .refusedScan(guardRef, reason):
            return StationAlert(id: self.id, time: time, kind: .refusedScan(renamed(guardRef), reason: reason))
        case let .guardDisconnectedDuringRound(guardRef, reason):
            return StationAlert(id: self.id, time: time,
                                kind: .guardDisconnectedDuringRound(renamed(guardRef), reason: reason))
        case .missedCheckpoints, .pairingFailed:
            return self
        }
    }
}
