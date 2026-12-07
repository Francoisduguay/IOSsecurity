import Foundation
import CryptoKit

/// Everything the station keeps between launches: checkpoints, paired guards, each phone's last
/// scan counter, the round log (with the evidence of every accepted scan) and the current round.
/// Saved encrypted (see `BackupFile`).
public struct StationBackup: Codable, Equatable {
    public static let currentVersion = 1

    public let version: Int
    public let checkpoints: CheckpointRegistry
    public let guards: PairedGuards
    /// Each paired phone's last accepted scan counter (public key X9.63 → counter).
    public let lastCounters: [Data: UInt64]
    public let log: StationLog
    public let round: Round?

    public init(checkpoints: CheckpointRegistry, guards: PairedGuards, lastCounters: [Data: UInt64], log: StationLog,
                round: Round?) {
        version = Self.currentVersion
        self.checkpoints = checkpoints
        self.guards = guards
        self.lastCounters = lastCounters
        self.log = log
        self.round = round
    }

    private enum CodingKeys: String, CodingKey {
        case version, checkpoints, guards, lastCounters, log, round
    }

    /// The version is checked first; the checkpoints, the guards and the log run their own checks.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container,
                                                   debugDescription: "Unsupported backup version")
        }
        checkpoints = try container.decode(CheckpointRegistry.self, forKey: .checkpoints)
        guards = try container.decode(PairedGuards.self, forKey: .guards)
        lastCounters = try container.decode([Data: UInt64].self, forKey: .lastCounters)
        log = try container.decode(StationLog.self, forKey: .log)
        round = try container.decodeIfPresent(Round.self, forKey: .round)
    }
}
