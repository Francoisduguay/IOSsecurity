import Foundation
import CryptoKit

/// Station side: the checkpoints this station has issued. The station's own record, and the only
/// one it trusts.
///
/// Threats addressed (STRIDE, spoofing):
/// - an old printed or photographed code: regenerating a checkpoint gives it a new serial, and the
///   station only accepts the current serial, so every older copy of the code stops working;
/// - a deleted checkpoint: its codes still carry a valid station signature, but the station
///   refuses them because the checkpoint is no longer here.
///
/// See `ScanVerifier`, check 5.
public struct CheckpointRegistry: Equatable, Sendable {
    /// The current version of each checkpoint, in the order they were added.
    public private(set) var checkpoints: [Checkpoint] = []
    /// The number in the last ID given out (`CP-<number>`). IDs are never reused, even after a
    /// delete, so a line of the round log always points to one checkpoint.
    private var lastNumber = 0

    public init() {}

    /// The current version of the checkpoint with this ID, or nil if there is none.
    public func checkpoint(id: String) -> Checkpoint? {
        checkpoints.first { $0.id == id }
    }

    /// Adds a checkpoint, with a new ID and a new serial.
    /// Throws `CheckpointError` if the name or the zone breaks the rules; nothing is added then.
    @discardableResult
    public mutating func add(name: String, zone: CheckpointZone? = nil) throws -> Checkpoint {
        let checkpoint = try Checkpoint(id: "CP-\(lastNumber + 1)", name: name, serial: Checkpoint.newSerial(),
                                        zone: zone)
        lastNumber += 1
        checkpoints.append(checkpoint)
        return checkpoint
    }

    /// Gives the checkpoint a new serial. Print its new code: every older code stops working.
    @discardableResult
    public mutating func regenerate(id: String) throws -> Checkpoint {
        guard let index = checkpoints.firstIndex(where: { $0.id == id }) else {
            throw CheckpointRegistryError.unknownCheckpoint
        }
        let old = checkpoints[index]
        let renewed = try Checkpoint(id: old.id, name: old.name, serial: Checkpoint.newSerial(), zone: old.zone)
        checkpoints[index] = renewed
        return renewed
    }

    /// Deletes the checkpoint: its codes stop working.
    public mutating func remove(id: String) throws {
        guard let index = checkpoints.firstIndex(where: { $0.id == id }) else {
            throw CheckpointRegistryError.unknownCheckpoint
        }
        checkpoints.remove(at: index)
    }

    /// The text to print as the checkpoint's QR code, signed with the station's private key.
    public func code(for id: String, signingKey: P256.Signing.PrivateKey) throws -> String {
        guard let checkpoint = checkpoint(id: id) else {
            throw CheckpointRegistryError.unknownCheckpoint
        }
        return try CheckpointCode.make(for: checkpoint, signingKey: signingKey)
    }
}

/// Saved in the station's encrypted backup. Reading it back runs the checks again: every checkpoint
/// is valid (its own decoder checks it), IDs are unique, and the ID counter is not behind any
/// `CP-<number>` ID, so an ID is never given out twice.
extension CheckpointRegistry: Codable {
    private enum CodingKeys: String, CodingKey {
        case checkpoints, lastNumber
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let checkpoints = try container.decode([Checkpoint].self, forKey: .checkpoints)
        let lastNumber = try container.decode(Int.self, forKey: .lastNumber)
        guard lastNumber >= 0, Set(checkpoints.map(\.id)).count == checkpoints.count,
              checkpoints.allSatisfy({ (Self.number(in: $0.id) ?? 0) <= lastNumber }) else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "Invalid checkpoint registry"))
        }
        self.checkpoints = checkpoints
        self.lastNumber = lastNumber
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(checkpoints, forKey: .checkpoints)
        try container.encode(lastNumber, forKey: .lastNumber)
    }

    /// The number in an ID given out by `add` (`CP-12` → 12), or nil for any other ID.
    private static func number(in id: String) -> Int? {
        guard id.hasPrefix("CP-") else {
            return nil
        }
        return Int(id.dropFirst(3))
    }
}

public enum CheckpointRegistryError: Error, Equatable, Sendable, CustomStringConvertible {
    case unknownCheckpoint

    /// One sentence for the station's screen.
    public var description: String {
        switch self {
        case .unknownCheckpoint:
            return "There is no checkpoint with this ID at this station."
        }
    }
}
