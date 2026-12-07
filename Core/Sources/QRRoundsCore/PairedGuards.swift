import Foundation
import CryptoKit

/// A guard's phone paired with the station: the name written in the round log, and the public key
/// that checks the phone's signatures (handshakes and scans).
public struct GuardRecord: Equatable {
    /// Longest name, in characters.
    public static let maxNameLength = 60
    /// Longest name, in UTF-8 bytes (see `Checkpoint.maxNameBytes` for why).
    public static let maxNameBytes = 240

    public let name: String
    public let publicKey: P256.Signing.PublicKey
    /// The public key in X9.63 format (65 bytes): the phone's identity at the station.
    public let id: Data

    /// Throws `PairedGuardsError.invalidName` if the name breaks the name rules.
    public init(name: String, publicKey: P256.Signing.PublicKey) throws {
        try Self.validateName(name)
        self.name = name
        self.publicKey = publicKey
        id = publicKey.x963Representation
    }

    /// 1 to 60 characters, not only spaces, no control or invisible characters (see `NameRules`).
    public static func validateName(_ name: String) throws {
        guard NameRules.problem(in: name, maxCharacters: maxNameLength, maxBytes: maxNameBytes) == nil else {
            throw PairedGuardsError.invalidName
        }
    }

    public static func == (lhs: GuardRecord, rhs: GuardRecord) -> Bool {
        lhs.name == rhs.name && lhs.id == rhs.id
    }
}

/// Station side: the phones paired with this station.
///
/// A phone is added only after the supervisor approves its pairing, and revoking it takes effect at
/// once (see `StationLink.revoke`).
public struct PairedGuards: Equatable {
    public private(set) var all: [GuardRecord] = []

    public init() {}

    /// The paired phone with this public key (X9.63 format), if any.
    public func record(id: Data) -> GuardRecord? {
        all.first { $0.id == id }
    }

    public mutating func add(_ record: GuardRecord) throws {
        guard self.record(id: record.id) == nil else {
            throw PairedGuardsError.alreadyPaired
        }
        all.append(record)
    }

    @discardableResult
    public mutating func remove(id: Data) throws -> GuardRecord {
        guard let index = all.firstIndex(where: { $0.id == id }) else {
            throw PairedGuardsError.unknownGuard
        }
        return all.remove(at: index)
    }

    /// Corrects a guard's name (the guard's right to rectification, see docs/privacy-gdpr.md). The key
    /// stays the same. Throws `PairedGuardsError.unknownGuard` or `.invalidName`.
    @discardableResult
    public mutating func rename(id: Data, to name: String) throws -> GuardRecord {
        guard let index = all.firstIndex(where: { $0.id == id }) else {
            throw PairedGuardsError.unknownGuard
        }
        let renamed = try GuardRecord(name: name, publicKey: all[index].publicKey)
        all[index] = renamed
        return renamed
    }
}

/// Saved in the station's encrypted backup as the name and the public key (X9.63). Reading it back
/// runs the same checks as `init`: the name rules, and a key that is a point on the curve.
extension GuardRecord: Codable {
    private enum CodingKeys: String, CodingKey {
        case name, publicKey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keyBytes = try container.decode(Data.self, forKey: .publicKey)
        guard keyBytes.count == 65, let key = try? P256.Signing.PublicKey(x963Representation: keyBytes) else {
            throw DecodingError.dataCorruptedError(forKey: .publicKey, in: container, debugDescription: "Invalid key")
        }
        try self.init(name: container.decode(String.self, forKey: .name), publicKey: key)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(id, forKey: .publicKey)
    }
}

/// Saved as a list of records. Reading it back refuses a key listed twice.
extension PairedGuards: Codable {
    public init(from decoder: Decoder) throws {
        let all = try decoder.singleValueContainer().decode([GuardRecord].self)
        guard Set(all.map(\.id)).count == all.count else {
            throw DecodingError.dataCorrupted(DecodingError.Context(
                codingPath: decoder.codingPath, debugDescription: "A phone is listed twice"))
        }
        self.all = all
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(all)
    }
}

public enum PairedGuardsError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidName
    case alreadyPaired
    case unknownGuard

    /// One sentence for the screen.
    public var description: String {
        switch self {
        case .invalidName:
            return "The guard's name must have 1 to 60 characters (240 bytes at most), and no control or "
                + "invisible characters."
        case .alreadyPaired:
            return "This phone is already paired with the station."
        case .unknownGuard:
            return "This phone is not paired with the station."
        }
    }
}
