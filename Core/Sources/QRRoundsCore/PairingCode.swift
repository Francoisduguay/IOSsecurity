import Foundation
import CryptoKit

/// The pairing QR code shown on the station's screen. A guard's phone scans it to pair.
///
/// Format: `QRR1P.<station key>.<service name>.<secret>.<expiry>`
/// - station key: the station's public signing key (P-256, X9.63 format, 65 bytes), in Base64URL;
/// - service name: the station's Bonjour name, so the phone can find it on the network (UTF-8, in Base64URL);
/// - secret: 16 random bytes, in Base64URL, good for one pairing attempt;
/// - expiry: when the code stops working, in seconds since 1970 (5 minutes after it was made).
///
/// The code is not signed: it IS the starting point of trust. The phone learns the station's key
/// from the screen it is pointed at, and pins it: a fake Mac on the network can't sign with that key
/// (see `Handshake`). The secret proves to the station that the phone really scanned this screen.
public struct PairingCode: Equatable {
    public static let prefix = "QRR1P."
    /// Size of `secret`, in bytes.
    public static let secretSize = 16
    /// How long a code works, in seconds.
    public static let lifetime: TimeInterval = 300
    /// Bonjour names are at most 63 bytes of UTF-8.
    public static let maxServiceNameBytes = 63
    /// A real code is about 220 characters. Refusing huge input is cheap protection against abuse.
    static let maxLength = 400
    /// How far the phone's clock may be from the station's, as everywhere else in the project.
    static let maxClockSkew: TimeInterval = 120

    public let stationKey: P256.Signing.PublicKey
    public let serviceName: String
    public let secret: Data
    public let expiresAt: Date

    /// No checks here: `make` and `parse` check the fields before calling it.
    init(stationKey: P256.Signing.PublicKey, serviceName: String, secret: Data, expiresAt: Date) {
        self.stationKey = stationKey
        self.serviceName = serviceName
        self.secret = secret
        self.expiresAt = expiresAt
    }

    /// Station side: a new code, with a fresh secret from CryptoKit's secure random generator.
    public static func make(stationKey: P256.Signing.PublicKey, serviceName: String, now: Date) throws -> PairingCode {
        try validateServiceName(serviceName)
        return PairingCode(stationKey: stationKey, serviceName: serviceName, secret: SecureRandom.bytes(secretSize),
                           expiresAt: expiry(from: now))
    }

    /// 5 minutes from `now`, in whole seconds, as written in the code.
    static func expiry(from now: Date) -> Date {
        Date(timeIntervalSince1970: (now.timeIntervalSince1970 + lifetime).rounded(.down))
    }

    /// 1 to 63 bytes, not only spaces, no control or invisible characters (see `NameRules`).
    public static func validateServiceName(_ name: String) throws {
        guard NameRules.problem(in: name, maxCharacters: maxServiceNameBytes, maxBytes: maxServiceNameBytes) == nil else {
            throw PairingCodeError.invalidServiceName
        }
    }

    /// The text to put in the QR code.
    public var text: String {
        Self.prefix + [stationKey.x963Representation.base64URLEncodedString(),
                       Data(serviceName.utf8).base64URLEncodedString(),
                       secret.base64URLEncodedString(),
                       String(Int64(expiresAt.timeIntervalSince1970))].joined(separator: ".")
    }

    /// Phone side: reads a scanned QR code. Every field is checked (size, format, range) before the
    /// code is used. Throws `PairingCodeError`.
    public static func parse(_ text: String, now: Date) throws -> PairingCode {
        guard text.utf8.count <= maxLength, text.hasPrefix(prefix) else {
            throw PairingCodeError.notAPairingCode
        }
        let parts = text.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4,
              let keyBytes = Data(base64URLEncoded: parts[0]), keyBytes.count == 65,
              let nameBytes = Data(base64URLEncoded: parts[1]), nameBytes.count <= maxServiceNameBytes,
              let serviceName = String(data: nameBytes, encoding: .utf8),
              (try? validateServiceName(serviceName)) != nil,
              let secret = Data(base64URLEncoded: parts[2]), secret.count == secretSize,
              let expirySeconds = wholeSeconds(parts[3]),
              let stationKey = try? P256.Signing.PublicKey(x963Representation: keyBytes) else {
            throw PairingCodeError.notAPairingCode
        }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(expirySeconds))
        guard now <= expiresAt else {
            throw PairingCodeError.expired
        }
        // The station never makes a code that lasts longer: an expiry further away is not one of ours.
        guard expiresAt.timeIntervalSince(now) <= lifetime + maxClockSkew else {
            throw PairingCodeError.notAPairingCode
        }
        return PairingCode(stationKey: stationKey, serviceName: serviceName, secret: secret, expiresAt: expiresAt)
    }

    /// 1 to 12 ASCII digits: no sign, no spaces.
    private static func wholeSeconds(_ text: String) -> Int64? {
        guard (1...12).contains(text.utf8.count),
              text.utf8.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }) else {
            return nil
        }
        return Int64(text)
    }

    /// Two codes are the same if their text is the same (CryptoKit keys can't be compared directly).
    public static func == (lhs: PairingCode, rhs: PairingCode) -> Bool {
        lhs.text == rhs.text
    }
}

public enum PairingCodeError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Not one of our pairing codes (another QR code, a damaged code, a field of the wrong size).
    case notAPairingCode
    /// The code's 5 minutes are over.
    case expired
    /// The station's Bonjour name breaks the name rules.
    case invalidServiceName

    /// One sentence for the screen.
    public var description: String {
        switch self {
        case .notAPairingCode:
            return "This is not a QR Rounds pairing code."
        case .expired:
            return "This pairing code has expired: ask the supervisor to show a new one."
        case .invalidServiceName:
            return "The station's name must have 1 to 63 bytes, and no control or invisible characters."
        }
    }
}

/// The phone's proof that it scanned the pairing code: HMAC-SHA256, keyed with the code's secret,
/// over a label, the handshake's transcript hash and the guard's public key.
///
/// It is tied to one connection (the transcript) and to the key being paired, so a proof seen once
/// can't be reused for another connection or another key.
enum PairingProof {
    /// Label MACed with the rest ("domain separation"), so this MAC can't stand for anything else.
    static let domain = Data("QRR1-PAIRING-PROOF\u{0}".utf8)
    /// Size of an HMAC-SHA256, in bytes.
    static let size = 32

    static func make(secret: Data, transcript: Data, guardKey: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: domain + transcript + guardKey, using: SymmetricKey(data: secret)))
    }

    /// Compared in constant time by CryptoKit.
    static func isValid(_ proof: Data, secret: Data, transcript: Data, guardKey: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: domain + transcript + guardKey,
                                               using: SymmetricKey(data: secret))
    }
}
