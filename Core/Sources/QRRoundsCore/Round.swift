import Foundation

/// A checkpoint as a round or the log names it.
public struct RoundCheckpoint: Codable, Equatable, Sendable {
    public let id: String
    public let name: String

    public init(_ checkpoint: Checkpoint) {
        id = checkpoint.id
        name = checkpoint.name
    }
}

public enum RoundOutcome: String, Codable, Sendable {
    /// Every checkpoint was visited before the time limit.
    case completed
    /// The time limit passed first: the checkpoints not visited are reported.
    case timeUp
    /// The supervisor stopped the round.
    case stopped
}

/// The first accepted scan of a checkpoint during a round.
public struct RoundVisit: Codable, Equatable, Sendable {
    public let checkpointID: String
    /// The station's clock.
    public let time: Date
    /// The guard's phone (public key, X9.63), or nil once the guard's entries were deleted.
    public internal(set) var guardID: Data?
}

/// A round: checkpoints to visit before a time limit. Any paired guard's accepted scan counts.
public struct Round: Codable, Equatable, Sendable {
    /// From 1 minute to 24 hours.
    public static let durationRange: ClosedRange<TimeInterval> = 60...86_400

    /// 1, 2, 3… for this station.
    public let number: Int
    public let checkpoints: [RoundCheckpoint]
    public let startedAt: Date
    public let deadline: Date
    /// The first accepted scan of each checkpoint, in order.
    public private(set) var visits: [RoundVisit] = []
    public private(set) var endedAt: Date?
    /// Nil while the round is running.
    public private(set) var outcome: RoundOutcome?

    /// Throws `RoundError`.
    init(number: Int, checkpoints: [Checkpoint], duration: TimeInterval, now: Date) throws {
        // NaN is refused too: `contains` is false for it.
        guard Self.durationRange.contains(duration) else {
            throw RoundError.invalidDuration
        }
        guard !checkpoints.isEmpty else {
            throw RoundError.noCheckpoints
        }
        guard Set(checkpoints.map(\.id)).count == checkpoints.count else {
            throw RoundError.duplicateCheckpoint
        }
        self.number = number
        self.checkpoints = checkpoints.map(RoundCheckpoint.init)
        startedAt = now
        deadline = now.addingTimeInterval(duration)
    }

    public var isRunning: Bool {
        outcome == nil
    }

    /// The checkpoints not visited (yet).
    public var missed: [RoundCheckpoint] {
        checkpoints.filter { visit(of: $0.id) == nil }
    }

    public func visit(of checkpointID: String) -> RoundVisit? {
        visits.first { $0.checkpointID == checkpointID }
    }

    /// An accepted scan at `time`. Returns true if it counts for this round: the round is running,
    /// the time limit has not passed, and the checkpoint is one of the round's. Only the first scan
    /// of a checkpoint is kept as its visit.
    mutating func recordScan(of checkpointID: String, by guardID: Data, at time: Date) -> Bool {
        guard isRunning, time <= deadline, checkpoints.contains(where: { $0.id == checkpointID }) else {
            return false
        }
        if visit(of: checkpointID) == nil {
            visits.append(RoundVisit(checkpointID: checkpointID, time: time, guardID: guardID))
        }
        return true
    }

    mutating func end(_ outcome: RoundOutcome, at time: Date) {
        guard isRunning else {
            return
        }
        self.outcome = outcome
        endedAt = time
    }

    /// Removes a guard from the visits (right to erasure): the visits stay, without the guard.
    mutating func forgetGuard(id: Data) {
        for index in visits.indices where visits[index].guardID == id {
            visits[index].guardID = nil
        }
    }
}

public enum RoundError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidDuration
    case noCheckpoints
    case duplicateCheckpoint
    case unknownCheckpoint
    case roundInProgress

    public var description: String {
        switch self {
        case .invalidDuration:
            return "A round lasts from 1 minute to 24 hours."
        case .noCheckpoints:
            return "Choose at least one checkpoint for the round."
        case .duplicateCheckpoint:
            return "A checkpoint is listed twice in the round."
        case .unknownCheckpoint:
            return "A checkpoint of the round no longer exists."
        case .roundInProgress:
            return "A round is already running: stop it first."
        }
    }
}
