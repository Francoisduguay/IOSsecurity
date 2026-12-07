import Foundation
import CryptoKit

/// The handshake that starts EVERY connection between a phone and the station.
///
/// Known pattern, nothing invented: signed ephemeral Diffie-Hellman over the full handshake
/// transcript, the idea behind TLS 1.3's signature-based handshake and the SIGMA protocols.
///
/// 1. Phone → station, `Hello`: protocol version, a new ephemeral P-256 ECDH public key, 16 random
///    bytes (nonce), the phone's time.
/// 2. Station → phone, `StationHello`: the station's new ephemeral ECDH public key, a 16-byte random
///    challenge, the station's time, and a signature with the station's long-term key over the
///    transcript hash. The phone checks it with the key pinned from the pairing QR code: a fake Mac
///    or a man-in-the-middle can't make that signature, so the phone aborts.
/// 3. Both sides compute the ECDH shared secret and derive with HKDF-SHA256 (salt: the transcript
///    hash) one AES-256-GCM key per direction and the 6-digit comparison code. The ephemeral private
///    keys are dropped right after, so a key stolen later can't decrypt this session (forward
///    secrecy, slide 17).
/// 4. Phone → station, encrypted (`GuardIdentity`): the guard's name and long-term public key, and
///    the guard's signature over the transcript hash, which contains the station's challenge
///    (challenge-response, slide 18). For a first pairing, also the `PairingProof`.
///
/// The transcript hash is SHA-256 over a label, the station's long-term public key, the Hello, and
/// the StationHello without its signature. Every field has a fixed size, so the bytes can only be
/// read one way, and changing any byte changes the hash.
enum Handshake {
    static let version: UInt8 = 1
    /// Size of the phone's nonce and of the station's challenge, in bytes.
    static let randomSize = 16
    /// A P-256 public key in X9.63 format (uncompressed), in bytes.
    static let publicKeySize = 65
    /// A raw ECDSA P-256 signature, in bytes.
    static let signatureSize = 64
    /// How far the other side's clock may be from ours, in seconds.
    static let maxClockSkew: TimeInterval = 120
    /// The whole handshake must be done within 10 seconds (denial of service, slide 14).
    static let timeout: TimeInterval = 10

    /// One label for every hash, signature and key derivation ("domain separation"): a value made
    /// for one purpose can never be taken for another.
    static let transcriptLabel = Data("QRR1-TRANSCRIPT\u{0}".utf8)
    static let stationSignatureLabel = Data("QRR1-HANDSHAKE-STATION\u{0}".utf8)
    static let guardSignatureLabel = Data("QRR1-HANDSHAKE-GUARD\u{0}".utf8)
    static let phoneToStationLabel = Data("QRR1 key phone to station".utf8)
    static let stationToPhoneLabel = Data("QRR1 key station to phone".utf8)
    static let comparisonCodeLabel = Data("QRR1 comparison code".utf8)

    static func transcriptHash(stationKey: P256.Signing.PublicKey, hello: Data, stationHelloBody: Data) -> Data {
        var hash = SHA256()
        hash.update(data: transcriptLabel)
        hash.update(data: stationKey.x963Representation)
        hash.update(data: hello)
        hash.update(data: stationHelloBody)
        return Data(hash.finalize())
    }

    /// What the station signs with its long-term key.
    static func stationSigningInput(_ transcript: Data) -> Data {
        stationSignatureLabel + transcript
    }

    /// What the guard signs with its long-term key (in the app: the Secure Enclave, after Face ID).
    static func guardSigningInput(_ transcript: Data) -> Data {
        guardSignatureLabel + transcript
    }

    /// The session's secrets, the same on both sides: ECDH, then HKDF-SHA256 with the transcript
    /// hash as salt and one label per output.
    static func sessionSecrets(ourKey: P256.KeyAgreement.PrivateKey, theirKey: P256.KeyAgreement.PublicKey,
                               transcript: Data) throws -> SessionSecrets {
        let shared = try ourKey.sharedSecretFromKeyAgreement(with: theirKey)
        func derive(_ label: Data, byteCount: Int) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: label,
                                           outputByteCount: byteCount)
        }
        let codeNumber = derive(comparisonCodeLabel, byteCount: 8).withUnsafeBytes { bytes in
            bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        }
        return SessionSecrets(phoneToStation: derive(phoneToStationLabel, byteCount: 32),
                              stationToPhone: derive(stationToPhoneLabel, byteCount: 32),
                              comparisonCode: sixDigits(codeNumber % 1_000_000))
    }

    /// `number` (below 1,000,000) with leading zeros: 42 → "000042".
    static func sixDigits(_ number: UInt64) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, 6 - digits.count)) + digits
    }

    /// Milliseconds since 1970, as written in the hellos.
    static func millis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// True if `millis` is within `maxClockSkew` of `now`, in either direction.
    static func isFresh(_ millis: Int64, now: Date) -> Bool {
        abs(TimeInterval(millis) / 1000 - now.timeIntervalSince1970) <= maxClockSkew
    }
}

/// The secrets of one connection. Never stored, never sent.
struct SessionSecrets {
    let phoneToStation: SymmetricKey
    let stationToPhone: SymmetricKey
    /// Shown on both screens at a first pairing: the supervisor checks they are the same.
    let comparisonCode: String
}

/// The fields both hellos share, at fixed places:
/// `[version: 1][type: 1][ephemeral ECDH key: 65][16 random bytes][time in ms, big-endian: 8]`.
/// The type byte means a Hello can never be taken for a StationHello, or the other way round.
struct HelloFields {
    static let size = 2 + Handshake.publicKeySize + Handshake.randomSize + 8
    static let helloType: UInt8 = 1
    static let stationHelloType: UInt8 = 2

    let ephemeralKey: P256.KeyAgreement.PublicKey
    let random: Data
    let timestampMillis: Int64

    static func encode(type: UInt8, ephemeralKey: P256.KeyAgreement.PublicKey, random: Data, now: Date) -> Data {
        Data([Handshake.version, type]) + ephemeralKey.x963Representation + random
            + Data(bigEndian: UInt64(bitPattern: Handshake.millis(now)))
    }

    /// Checks, cheapest first: version, size and type, time; then the key (parsing a key costs more).
    static func decode(_ fields: Data, type: UInt8, now: Date) throws -> HelloFields {
        let bytes = Data(fields)
        guard bytes.first == Handshake.version else {
            throw LinkError.unsupportedVersion
        }
        guard bytes.count == size, bytes[1] == type,
              let time = bytes.dropFirst(size - 8).readBigEndian(UInt64.self) else {
            throw LinkError.malformedHandshake
        }
        let millis = Int64(bitPattern: time)
        guard Handshake.isFresh(millis, now: now) else {
            throw LinkError.staleTimestamp
        }
        let keyEnd = 2 + Handshake.publicKeySize
        guard let key = try? P256.KeyAgreement.PublicKey(x963Representation: bytes[2..<keyEnd]) else {
            throw LinkError.malformedHandshake
        }
        return HelloFields(ephemeralKey: key, random: Data(bytes[keyEnd..<(keyEnd + Handshake.randomSize)]),
                           timestampMillis: millis)
    }
}

/// Handshake message 1, phone → station, in clear (it holds nothing secret).
struct Hello {
    static let size = HelloFields.size
    /// The exact bytes sent and received: they go into the transcript hash as they are.
    let bytes: Data
    let fields: HelloFields

    /// Station side: reads and checks a Hello. Throws `LinkError`.
    static func parse(_ bytes: Data, now: Date) throws -> Hello {
        Hello(bytes: Data(bytes), fields: try HelloFields.decode(bytes, type: HelloFields.helloType, now: now))
    }
}

/// Handshake message 2, station → phone, in clear: `[fields: 91][station signature: 64]`.
struct StationHello {
    static let size = HelloFields.size + Handshake.signatureSize
    /// The first 91 bytes, exactly as received: they go into the transcript hash.
    let body: Data
    let fields: HelloFields
    let signature: P256.Signing.ECDSASignature

    /// Phone side: reads and checks a StationHello, except its signature, which needs the
    /// transcript hash (see `PhoneLink`). Throws `LinkError`.
    static func parse(_ bytes: Data, now: Date) throws -> StationHello {
        let bytes = Data(bytes)
        guard bytes.first == Handshake.version else {
            throw LinkError.unsupportedVersion
        }
        guard bytes.count == size else {
            throw LinkError.malformedHandshake
        }
        let body = Data(bytes.prefix(HelloFields.size))
        let fields = try HelloFields.decode(body, type: HelloFields.stationHelloType, now: now)
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: bytes.suffix(Handshake.signatureSize)) else {
            throw LinkError.malformedHandshake
        }
        return StationHello(body: body, fields: fields, signature: signature)
    }
}

/// Handshake message 4, phone → station, sent ENCRYPTED as the phone's first channel message: who
/// the guard is, and the proofs.
///
/// A `GuardIdentity` can only hold valid fields: decoding checks every size and the name rules.
struct GuardIdentity {
    let name: String
    let guardKey: P256.Signing.PublicKey
    /// The guard's signature over `Handshake.guardSigningInput(transcript)`.
    let signature: P256.Signing.ECDSASignature
    /// Only for a first pairing: see `PairingProof`.
    let pairingProof: Data?

    /// The JSON form. `Data` fields are Base64 in JSON.
    private struct Wire: Codable {
        let name: String
        let guardKey: Data
        let signature: Data
        let pairingProof: Data?
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(Wire(name: name, guardKey: guardKey.x963Representation,
                                      signature: signature.rawRepresentation, pairingProof: pairingProof))
    }

    /// Throws `LinkError.malformedMessage` if any field has the wrong size or format.
    static func decode(_ data: Data) throws -> GuardIdentity {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data),
              (try? GuardRecord.validateName(wire.name)) != nil,
              wire.guardKey.count == Handshake.publicKeySize,
              wire.signature.count == Handshake.signatureSize,
              wire.pairingProof.map({ $0.count == PairingProof.size }) ?? true,
              let guardKey = try? P256.Signing.PublicKey(x963Representation: wire.guardKey),
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: wire.signature) else {
            throw LinkError.malformedMessage
        }
        return GuardIdentity(name: wire.name, guardKey: guardKey, signature: signature, pairingProof: wire.pairingProof)
    }
}
