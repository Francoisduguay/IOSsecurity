import Foundation

/// A guard as the round log names them: the name (it can be corrected, see `StationLog.renameGuard`)
/// and the phone's public key (X9.63), which identifies the guard at the station.
public struct GuardRef: Codable, Equatable, Hashable, Sendable {
    public internal(set) var name: String
    public let id: Data

    public init(_ record: GuardRecord) {
        name = record.name
        id = record.id
    }

    init(name: String, id: Data) {
        self.name = name
        self.id = id
    }
}

/// An accepted scan in the round log, with its evidence.
public struct ScanRecord: Codable, Equatable, Sendable {
    public internal(set) var guardRef: GuardRef
    public let checkpointID: String
    public let checkpointName: String
    /// The warnings shown with the scan (counter gap, no GPS position, poor GPS accuracy).
    public let warnings: [String]
    /// The round this scan counted for, if any.
    public let round: Int?
    /// The exact bytes the phone signed, and its signature: anyone can check them again later
    /// (see `checkEvidence(stationKey:)`).
    public let evidence: SignedScan
}

/// What happened, for the round log. Reasons are stored as the sentence shown at the time.
public enum LogEvent: Codable, Equatable, Sendable {
    case stationStarted
    case scanAccepted(ScanRecord)
    case scanRefused(GuardRef, reason: String)
    case pairingFailed(reason: String)
    case guardPaired(GuardRef)
    /// The guard's name was corrected (the new name; earlier lines are corrected too).
    case guardRenamed(GuardRef)
    case guardRevoked(GuardRef)
    case guardConnected(GuardRef)
    case guardDisconnected(GuardRef, reason: String)
    /// A connection closed before any guard was identified on it.
    case connectionRefused(reason: String)
    /// Refused connections beyond the first few of a minute are counted, not logged one by one.
    case connectionsNotLogged(count: Int)
    case checkpointAdded(RoundCheckpoint)
    case checkpointRegenerated(RoundCheckpoint)
    case checkpointDeleted(RoundCheckpoint)
    case roundStarted(number: Int, checkpoints: [RoundCheckpoint], deadline: Date)
    case roundEnded(number: Int, outcome: RoundOutcome, missed: [RoundCheckpoint])
    /// A guard's entries were deleted at their request (no name kept).
    case guardEntriesDeleted(count: Int)
    /// Entries older than the retention period were deleted.
    case entriesExpired(count: Int)

    /// The guard this entry is about, if any.
    public var guardRef: GuardRef? {
        switch self {
        case let .scanAccepted(record):
            return record.guardRef
        case let .scanRefused(guardRef, _), let .guardPaired(guardRef), let .guardRenamed(guardRef),
             let .guardRevoked(guardRef), let .guardConnected(guardRef), let .guardDisconnected(guardRef, _):
            return guardRef
        default:
            return nil
        }
    }

    /// A refusal or a failure: the log screen shows it in another color.
    public var isProblem: Bool {
        switch self {
        case .scanRefused, .pairingFailed, .connectionRefused, .connectionsNotLogged:
            return true
        case let .scanAccepted(record):
            return !record.warnings.isEmpty
        case let .guardDisconnected(_, reason):
            return reason != LinkError.connectionLost.description
                && reason != LinkError.replacedByNewConnection.description
                && reason != LinkError.guardRevoked.description
        case let .roundEnded(_, _, missed):
            return !missed.isEmpty
        default:
            return false
        }
    }

    /// One line for the log screen. Times are shown by the app, in the supervisor's format.
    public var text: String {
        switch self {
        case .stationStarted:
            return "Station started."
        case let .scanAccepted(record):
            let round = record.round.map { " (round \($0))" } ?? ""
            return (["\(record.guardRef.name) scanned \(record.checkpointName) [\(record.checkpointID)]: accepted\(round)."]
                + record.warnings).joined(separator: " ")
        case let .scanRefused(guardRef, reason):
            return "\(guardRef.name): scan refused. \(reason)"
        case let .pairingFailed(reason):
            return "Pairing failed. \(reason)"
        case let .guardPaired(guardRef):
            return "\(guardRef.name)'s phone was paired (approved by the supervisor)."
        case let .guardRenamed(guardRef):
            return "A guard's name was corrected to \(guardRef.name)."
        case let .guardRevoked(guardRef):
            return "\(guardRef.name)'s phone was revoked."
        case let .guardConnected(guardRef):
            return "\(guardRef.name)'s phone connected."
        case let .guardDisconnected(guardRef, reason):
            return "\(guardRef.name)'s phone disconnected. \(reason)"
        case let .connectionRefused(reason):
            return "A connection was refused. \(reason)"
        case let .connectionsNotLogged(count):
            return "\(count) more connection(s) were refused in the same minute (counted, not logged one by one)."
        case let .checkpointAdded(checkpoint):
            return "Checkpoint added: \(checkpoint.name) [\(checkpoint.id)]."
        case let .checkpointRegenerated(checkpoint):
            return "New QR code for \(checkpoint.name) [\(checkpoint.id)]: its older codes no longer work."
        case let .checkpointDeleted(checkpoint):
            return "Checkpoint deleted: \(checkpoint.name) [\(checkpoint.id)]. Its codes no longer work."
        case let .roundStarted(number, checkpoints, _):
            return "Round \(number) started: \(checkpoints.map(\.name).joined(separator: ", "))."
        case let .roundEnded(number, outcome, missed):
            let notVisited = missed.isEmpty ? "" : " Not visited: \(missed.map(\.name).joined(separator: ", "))."
            switch outcome {
            case .completed:
                return "Round \(number) completed: every checkpoint was visited."
            case .timeUp:
                return "Round \(number) reached its time limit.\(notVisited)"
            case .stopped:
                return "Round \(number) was stopped by the supervisor.\(notVisited)"
            }
        case let .guardEntriesDeleted(count):
            return "\(count) entries about one guard were deleted at the guard's request."
        case let .entriesExpired(count):
            return "\(count) entries older than \(StationLog.retentionDays) days were deleted (retention)."
        }
    }

    /// The same event, with the guard `id` renamed.
    func renamingGuard(_ id: Data, to name: String) -> LogEvent {
        func renamed(_ guardRef: GuardRef) -> GuardRef {
            guardRef.id == id ? GuardRef(name: name, id: id) : guardRef
        }
        switch self {
        case let .scanAccepted(record):
            var record = record
            record.guardRef = renamed(record.guardRef)
            return .scanAccepted(record)
        case let .scanRefused(guardRef, reason):
            return .scanRefused(renamed(guardRef), reason: reason)
        case let .guardPaired(guardRef):
            return .guardPaired(renamed(guardRef))
        case let .guardRenamed(guardRef):
            return .guardRenamed(renamed(guardRef))
        case let .guardRevoked(guardRef):
            return .guardRevoked(renamed(guardRef))
        case let .guardConnected(guardRef):
            return .guardConnected(renamed(guardRef))
        case let .guardDisconnected(guardRef, reason):
            return .guardDisconnected(renamed(guardRef), reason: reason)
        default:
            return self
        }
    }
}

public struct LogEntry: Codable, Equatable, Identifiable, Sendable {
    /// 1, 2, 3… in the order of the log. Never reused, even after entries are deleted.
    public let id: Int
    /// The station's clock.
    public let time: Date
    public internal(set) var event: LogEvent
}

/// The station's round log: what happened, in order, kept in the encrypted backup.
public struct StationLog: Codable, Equatable, Sendable {
    /// How long entries are kept, in days (docs/privacy-gdpr.md: 60 days, deleted when the station
    /// starts and every day, see `StationController`).
    public static let retentionDays = 60

    public private(set) var entries: [LogEntry] = []
    private var nextID = 1

    public init() {}

    @discardableResult
    mutating func append(_ event: LogEvent, at time: Date) -> LogEntry {
        let entry = LogEntry(id: nextID, time: time, event: event)
        nextID += 1
        entries.append(entry)
        return entry
    }

    /// Deletes the entries older than `cutoff`, and returns how many.
    mutating func removeEntries(before cutoff: Date) -> Int {
        let count = entries.count
        entries.removeAll { $0.time < cutoff }
        return count - entries.count
    }

    /// Every guard the log names, once each, in the order they first appear: the paired ones and
    /// the revoked ones whose entries are still there (they keep their rights of access and erasure).
    public var guardRefs: [GuardRef] {
        var seen = Set<Data>()
        return entries.compactMap { entry in
            guard let guardRef = entry.event.guardRef, seen.insert(guardRef.id).inserted else {
                return nil
            }
            return guardRef
        }
    }

    /// The entries about one guard (right of access).
    public func entries(ofGuard id: Data) -> [LogEntry] {
        entries.filter { $0.event.guardRef?.id == id }
    }

    /// Deletes the entries about one guard (right to erasure), and returns how many.
    mutating func removeEntries(ofGuard id: Data) -> Int {
        let count = entries.count
        entries.removeAll { $0.event.guardRef?.id == id }
        return count - entries.count
    }

    /// Corrects a guard's name in every entry (right to rectification).
    mutating func renameGuard(id: Data, to name: String) {
        for index in entries.indices {
            entries[index].event = entries[index].event.renamingGuard(id, to: name)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case entries, nextID
    }

    /// Reading it back checks that the numbers go up and are below the next one, so a number is
    /// never given out twice.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let entries = try container.decode([LogEntry].self, forKey: .entries)
        let nextID = try container.decode(Int.self, forKey: .nextID)
        let ids = entries.map(\.id)
        guard zip(ids, ids.dropFirst()).allSatisfy({ $0 < $1 }), (ids.last ?? 0) < nextID, (ids.first ?? 1) >= 1 else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "Invalid log numbers"))
        }
        self.entries = entries
        self.nextID = nextID
    }
}
