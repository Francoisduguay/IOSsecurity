import Foundation
import CryptoKit

/// The encrypted channel after the handshake: one per connection.
///
/// - AES-256-GCM, with one key per direction (see `Handshake.sessionSecrets`).
/// - The 12-byte nonce is the 64-bit message number padded with zeros: `[0, 0, 0, 0][number]`.
///   Each direction has its own key and counts from 0, and every connection has new keys, so a
///   nonce is never used twice with the same key.
/// - A frame is `[message number: 8][ciphertext][tag: 16]`. The receiver only accepts the number it
///   expects next, checked before decrypting: a replayed, reordered or dropped message is detected,
///   and the connection is closed.
/// - The transcript hash is authenticated as additional data: a message only opens in the
///   connection it was made for.
struct SecureChannel {
    static let numberSize = 8
    static let tagSize = 16

    /// The handshake's transcript hash.
    let transcript: Data
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    /// The number the next message sent will carry.
    private(set) var nextSendNumber: UInt64 = 0
    /// The only number accepted next.
    private(set) var nextReceiveNumber: UInt64 = 0

    init(transcript: Data, sendKey: SymmetricKey, receiveKey: SymmetricKey) {
        self.transcript = transcript
        self.sendKey = sendKey
        self.receiveKey = receiveKey
    }

    /// `[0, 0, 0, 0]` followed by the message number, big-endian.
    static func nonce(_ number: UInt64) throws -> AES.GCM.Nonce {
        try AES.GCM.Nonce(data: Data(repeating: 0, count: 4) + Data(bigEndian: number))
    }

    /// Encrypts `plaintext` as the next message, and returns the frame's content.
    mutating func seal(_ plaintext: Data) throws -> Data {
        let number = nextSendNumber
        // Not reachable in practice (a million messages a second for 584,000 years), but the number
        // must never wrap around: that would reuse a nonce.
        guard number < UInt64.max else {
            throw LinkError.messageLimit
        }
        let box = try AES.GCM.seal(plaintext, using: sendKey, nonce: Self.nonce(number), authenticating: transcript)
        nextSendNumber = number + 1
        return Data(bigEndian: number) + box.ciphertext + box.tag
    }

    /// Checks the message number, then decrypts and authenticates. Throws `LinkError`.
    mutating func open(_ payload: Data) throws -> (number: UInt64, plaintext: Data) {
        let bytes = Data(payload)
        guard bytes.count >= Self.numberSize + Self.tagSize, let number = bytes.readBigEndian(UInt64.self) else {
            throw LinkError.malformedMessage
        }
        // The cheap check first: exactly the next number, or the connection is closed.
        guard number == nextReceiveNumber else {
            throw number < nextReceiveNumber ? LinkError.replayedMessage : LinkError.missingMessage
        }
        guard number < UInt64.max else {
            throw LinkError.messageLimit
        }
        guard let box = try? AES.GCM.SealedBox(nonce: Self.nonce(number),
                                               ciphertext: bytes[Self.numberSize..<(bytes.count - Self.tagSize)],
                                               tag: bytes.suffix(Self.tagSize)),
              let plaintext = try? AES.GCM.open(box, using: receiveKey, authenticating: transcript) else {
            throw LinkError.tamperedMessage
        }
        nextReceiveNumber = number + 1
        return (number, plaintext)
    }
}

/// A message from the station, inside the channel. Every one is signed with the station's
/// long-term key and carries the station's time (slide 5):
/// `[type: 1][time in ms, big-endian: 8][signature: 64][body]`.
///
/// The signature covers a label, the transcript hash, the message number, the type, the time and
/// the body: a signed message is only valid at its place in its own connection.
enum StationMessage: Equatable {
    case pairingApproved
    case pairingRejected
    /// The challenge for the phone's next scan (16 bytes).
    case scanChallenge(Data)
    case scanResult(ScanResultMessage)

    static let label = Data("QRR1-STATION-MESSAGE\u{0}".utf8)
    static let headerSize = 1 + 8 + Handshake.signatureSize

    enum Kind: UInt8 {
        case pairingApproved = 1
        case pairingRejected = 2
        case scanChallenge = 3
        case scanResult = 4
    }

    var kind: Kind {
        switch self {
        case .pairingApproved: return .pairingApproved
        case .pairingRejected: return .pairingRejected
        case .scanChallenge: return .scanChallenge
        case .scanResult: return .scanResult
        }
    }

    func body() throws -> Data {
        switch self {
        case .pairingApproved, .pairingRejected:
            return Data()
        case .scanChallenge(let challenge):
            return challenge
        case .scanResult(let result):
            return try result.encoded()
        }
    }

    static func signingInput(transcript: Data, number: UInt64, kind: Kind, millis: Int64, body: Data) -> Data {
        label + transcript + Data(bigEndian: number) + Data([kind.rawValue])
            + Data(bigEndian: UInt64(bitPattern: millis)) + body
    }

    /// Station side: the signed plaintext for message `number` of the connection.
    func plaintext(number: UInt64, transcript: Data, stationKey: P256.Signing.PrivateKey, now: Date) throws -> Data {
        let millis = Handshake.millis(now)
        let body = try body()
        let signature = try stationKey.signature(for: Self.signingInput(transcript: transcript, number: number,
                                                                         kind: kind, millis: millis, body: body))
        return Data([kind.rawValue]) + Data(bigEndian: UInt64(bitPattern: millis)) + signature.rawRepresentation + body
    }

    /// Phone side: checks the size and type, the time (±120 s), then the station's signature, and
    /// only then reads the body. Throws `LinkError`.
    static func read(_ plaintext: Data, number: UInt64, transcript: Data, stationKey: P256.Signing.PublicKey,
                     now: Date) throws -> StationMessage {
        let bytes = Data(plaintext)
        guard bytes.count >= headerSize, let kind = Kind(rawValue: bytes[0]),
              let time = bytes.dropFirst(1).readBigEndian(UInt64.self) else {
            throw LinkError.malformedMessage
        }
        let millis = Int64(bitPattern: time)
        guard Handshake.isFresh(millis, now: now) else {
            throw LinkError.staleTimestamp
        }
        let body = Data(bytes.dropFirst(headerSize))
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: bytes[9..<headerSize]),
              stationKey.isValidSignature(signature, for: signingInput(transcript: transcript, number: number,
                                                                       kind: kind, millis: millis, body: body)) else {
            throw LinkError.badMessageSignature
        }
        switch kind {
        case .pairingApproved, .pairingRejected:
            guard body.isEmpty else {
                throw LinkError.malformedMessage
            }
            return kind == .pairingApproved ? .pairingApproved : .pairingRejected
        case .scanChallenge:
            guard body.count == ScanChallenges.size else {
                throw LinkError.malformedMessage
            }
            return .scanChallenge(body)
        case .scanResult:
            return .scanResult(try ScanResultMessage.decode(body))
        }
    }
}

/// The station's answer to a scan: accepted or refused, the sentence to show, and the challenge
/// for the next scan.
public struct ScanResultMessage: Equatable, Sendable {
    /// A real message is a few hundred bytes (a checkpoint name is 240 bytes at most).
    static let maxMessageBytes = 1_000

    public let accepted: Bool
    /// "Accepted: Main entrance." or the reason for the refusal.
    public let message: String
    public let nextChallenge: Data

    private struct Wire: Codable {
        let accepted: Bool
        let message: String
        let nextChallenge: Data
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(Wire(accepted: accepted, message: message, nextChallenge: nextChallenge))
    }

    /// Throws `LinkError.malformedMessage` if a field has the wrong size.
    static func decode(_ data: Data) throws -> ScanResultMessage {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              wire.message.utf8.count <= maxMessageBytes,
              wire.nextChallenge.count == ScanChallenges.size else {
            throw LinkError.malformedMessage
        }
        return ScanResultMessage(accepted: wire.accepted, message: wire.message, nextChallenge: wire.nextChallenge)
    }
}

/// A message from the phone, inside the channel: `[type: 1][body]`.
///
/// Both are signed by the guard's key: the identity carries the guard's handshake signature, and a
/// scan is a `SignedScan`, whose signed report holds its time and the station's challenge. That
/// counts as the message's signature, so the guard isn't asked for Face ID twice per scan.
enum PhoneMessage {
    case identity(GuardIdentity)
    case scan(SignedScan)

    enum Kind: UInt8 {
        case identity = 1
        case scan = 2
    }

    func plaintext() throws -> Data {
        switch self {
        case .identity(let identity):
            return Data([Kind.identity.rawValue]) + (try identity.encoded())
        case .scan(let scan):
            return Data([Kind.scan.rawValue]) + (try JSONEncoder().encode(scan))
        }
    }

    /// Station side: reads the type and the body, checking every size. Throws `LinkError`.
    static func read(_ plaintext: Data) throws -> PhoneMessage {
        let bytes = Data(plaintext)
        guard let first = bytes.first, let kind = Kind(rawValue: first) else {
            throw LinkError.malformedMessage
        }
        let body = Data(bytes.dropFirst())
        switch kind {
        case .identity:
            return .identity(try GuardIdentity.decode(body))
        case .scan:
            guard let scan = try? JSONDecoder().decode(SignedScan.self, from: body),
                  scan.report.count <= SignedScan.maxReportSize,
                  scan.signature.count == Handshake.signatureSize else {
                throw LinkError.malformedMessage
            }
            return .scan(scan)
        }
    }
}
