import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The handshake's building blocks: the two hellos, the transcript hash, the key schedule, the
/// guard's identity message. The full handshake runs in `SecureLinkTests`.
final class HandshakeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let stationKey = P256.Signing.PrivateKey()

    private func hello(key: P256.KeyAgreement.PrivateKey = .init(), at time: Date? = nil) -> Data {
        HelloFields.encode(type: HelloFields.helloType, ephemeralKey: key.publicKey,
                           random: Data(repeating: 1, count: 16), now: time ?? now)
    }

    private func stationHello(at time: Date? = nil) throws -> Data {
        let body = HelloFields.encode(type: HelloFields.stationHelloType, ephemeralKey: P256.KeyAgreement.PrivateKey().publicKey,
                                      random: Data(repeating: 2, count: 16), now: time ?? now)
        return body + (try stationKey.signature(for: body).rawRepresentation)
    }

    private func assertRefused(_ parse: @autoclosure () throws -> Any, _ expected: LinkError,
                               _ message: String = "", line: UInt = #line) {
        XCTAssertThrowsError(try parse(), message, line: line) { error in
            XCTAssertEqual(error as? LinkError, expected, message, line: line)
        }
    }

    private func bytes(_ key: SymmetricKey) -> Data {
        key.withUnsafeBytes { Data($0) }
    }

    // MARK: Hellos

    func testHelloRoundTrip() throws {
        let key = P256.KeyAgreement.PrivateKey()
        let bytes = hello(key: key)
        XCTAssertEqual(bytes.count, 91)
        let parsed = try Hello.parse(bytes, now: now)
        XCTAssertEqual(parsed.bytes, bytes)
        XCTAssertEqual(parsed.fields.ephemeralKey.x963Representation, key.publicKey.x963Representation)
        XCTAssertEqual(parsed.fields.random, Data(repeating: 1, count: 16))
        XCTAssertEqual(parsed.fields.timestampMillis, 1_800_000_000_000)
    }

    func testHelloChecks() {
        let good = hello()
        assertRefused(try Hello.parse(Data([2]) + good.dropFirst(), now: now), .unsupportedVersion)
        assertRefused(try Hello.parse(Data([0]) + good.dropFirst(), now: now), .unsupportedVersion)
        assertRefused(try Hello.parse(good.dropLast(), now: now), .malformedHandshake)
        assertRefused(try Hello.parse(good + Data([0]), now: now), .malformedHandshake)
        var wrongType = good
        wrongType[1] = HelloFields.stationHelloType
        assertRefused(try Hello.parse(wrongType, now: now), .malformedHandshake)
        var notAPoint = good
        notAPoint.replaceSubrange(3..<67, with: Data(repeating: 0, count: 64))
        assertRefused(try Hello.parse(notAPoint, now: now), .malformedHandshake)
    }

    /// ±120 s, in both directions.
    func testHelloTimeWindow() {
        XCTAssertNoThrow(try Hello.parse(hello(at: now.addingTimeInterval(-120)), now: now))
        XCTAssertNoThrow(try Hello.parse(hello(at: now.addingTimeInterval(120)), now: now))
        assertRefused(try Hello.parse(hello(at: now.addingTimeInterval(-120.001)), now: now), .staleTimestamp)
        assertRefused(try Hello.parse(hello(at: now.addingTimeInterval(120.001)), now: now), .staleTimestamp)
    }

    func testStationHelloChecks() throws {
        let good = try stationHello()
        XCTAssertEqual(good.count, 155)
        let parsed = try StationHello.parse(good, now: now)
        XCTAssertEqual(parsed.body, good.prefix(91))
        XCTAssertEqual(parsed.fields.random, Data(repeating: 2, count: 16))
        assertRefused(try StationHello.parse(good.dropLast(), now: now), .malformedHandshake)
        assertRefused(try StationHello.parse(Data([2]) + good.dropFirst(), now: now), .unsupportedVersion)
        var wrongType = good
        wrongType[1] = HelloFields.helloType
        assertRefused(try StationHello.parse(wrongType, now: now), .malformedHandshake)
        // A phone's Hello is never taken for a StationHello, even with 64 bytes added.
        assertRefused(try StationHello.parse(hello() + Data(repeating: 0, count: 64), now: now), .malformedHandshake)
        assertRefused(try StationHello.parse(try stationHello(at: now.addingTimeInterval(-121)), now: now), .staleTimestamp)
    }

    // MARK: Transcript hash

    /// Changing any byte of either hello, or the station key, changes the transcript hash.
    func testTranscriptCoversEveryByte() throws {
        let helloBytes = hello()
        let body = Data(try stationHello().prefix(HelloFields.size))
        func hash(_ key: P256.Signing.PublicKey, _ hello: Data, _ body: Data) -> Data {
            Handshake.transcriptHash(stationKey: key, hello: hello, stationHelloBody: body)
        }
        var seen: Set<Data> = [hash(stationKey.publicKey, helloBytes, body)]
        for index in 0..<helloBytes.count {
            var changed = helloBytes
            changed[index] ^= 1
            seen.insert(hash(stationKey.publicKey, changed, body))
        }
        for index in 0..<body.count {
            var changed = body
            changed[index] ^= 1
            seen.insert(hash(stationKey.publicKey, helloBytes, changed))
        }
        seen.insert(hash(P256.Signing.PrivateKey().publicKey, helloBytes, body))
        seen.insert(hash(stationKey.publicKey, body, helloBytes))
        XCTAssertEqual(seen.count, 1 + 91 + 91 + 1 + 1)
        XCTAssertTrue(seen.allSatisfy { $0.count == 32 })
    }

    // MARK: Key schedule

    func testBothSidesDeriveTheSameSecrets() throws {
        let phoneKey = P256.KeyAgreement.PrivateKey(), stationEphemeral = P256.KeyAgreement.PrivateKey()
        let transcript = Data(repeating: 7, count: 32)
        let phone = try Handshake.sessionSecrets(ourKey: phoneKey, theirKey: stationEphemeral.publicKey, transcript: transcript)
        let station = try Handshake.sessionSecrets(ourKey: stationEphemeral, theirKey: phoneKey.publicKey,
                                                   transcript: transcript)
        XCTAssertEqual(bytes(phone.phoneToStation), bytes(station.phoneToStation))
        XCTAssertEqual(bytes(phone.stationToPhone), bytes(station.stationToPhone))
        XCTAssertEqual(phone.comparisonCode, station.comparisonCode)
        // AES-256, one key per direction.
        XCTAssertEqual(bytes(phone.phoneToStation).count, 32)
        XCTAssertNotEqual(bytes(phone.phoneToStation), bytes(phone.stationToPhone))
        XCTAssertEqual(phone.comparisonCode.count, 6)
        XCTAssertTrue(phone.comparisonCode.allSatisfy { $0.isASCII && $0.isNumber })
    }

    /// The transcript is the HKDF salt: another transcript, other keys, even with the same ECDH keys.
    func testTranscriptChangesTheKeys() throws {
        let phoneKey = P256.KeyAgreement.PrivateKey(), stationEphemeral = P256.KeyAgreement.PrivateKey()
        let first = try Handshake.sessionSecrets(ourKey: phoneKey, theirKey: stationEphemeral.publicKey,
                                                 transcript: Data(repeating: 7, count: 32))
        let second = try Handshake.sessionSecrets(ourKey: phoneKey, theirKey: stationEphemeral.publicKey,
                                                  transcript: Data(repeating: 8, count: 32))
        XCTAssertNotEqual(bytes(first.phoneToStation), bytes(second.phoneToStation))
        XCTAssertNotEqual(bytes(first.stationToPhone), bytes(second.stationToPhone))
    }

    func testSixDigits() {
        XCTAssertEqual(Handshake.sixDigits(0), "000000")
        XCTAssertEqual(Handshake.sixDigits(42), "000042")
        XCTAssertEqual(Handshake.sixDigits(999_999), "999999")
    }

    // MARK: Guard identity

    func testGuardIdentityRoundTrip() throws {
        let guardKey = P256.Signing.PrivateKey()
        let signature = try guardKey.signature(for: Data("transcript".utf8))
        for proof in [Data(repeating: 5, count: 32), nil] {
            let identity = GuardIdentity(name: "Guard One", guardKey: guardKey.publicKey, signature: signature,
                                         pairingProof: proof)
            let decoded = try GuardIdentity.decode(try identity.encoded())
            XCTAssertEqual(decoded.name, "Guard One")
            XCTAssertEqual(decoded.guardKey.x963Representation, guardKey.publicKey.x963Representation)
            XCTAssertEqual(decoded.signature.rawRepresentation, signature.rawRepresentation)
            XCTAssertEqual(decoded.pairingProof, proof)
        }
    }

    private struct FakeIdentity: Encodable {
        var name = "Guard One"
        var guardKey = P256.Signing.PrivateKey().publicKey.x963Representation
        var signature = Data(repeating: 1, count: 64)
        var pairingProof: Data? = nil
    }

    /// A hacked phone can send anything: every field is checked.
    func testGuardIdentityChecksEveryField() throws {
        XCTAssertNoThrow(try GuardIdentity.decode(try JSONEncoder().encode(FakeIdentity())))
        var cases: [(String, FakeIdentity)] = []
        var identity = FakeIdentity()
        identity.guardKey = identity.guardKey.dropLast()
        cases.append(("key of 64 bytes", identity))
        identity = FakeIdentity()
        identity.guardKey = Data([4]) + Data(repeating: 0, count: 64)
        cases.append(("key not on the curve", identity))
        identity = FakeIdentity()
        identity.signature = Data(repeating: 1, count: 63)
        cases.append(("signature of 63 bytes", identity))
        identity = FakeIdentity()
        identity.pairingProof = Data(repeating: 1, count: 31)
        cases.append(("proof of 31 bytes", identity))
        for name in ["", "Guard\n1", String(repeating: "a", count: 61)] {
            identity = FakeIdentity()
            identity.name = name
            cases.append(("name \(name.debugDescription)", identity))
        }
        for (label, fake) in cases {
            assertRefused(try GuardIdentity.decode(try JSONEncoder().encode(fake)), .malformedMessage, label)
        }
        assertRefused(try GuardIdentity.decode(Data("not json".utf8)), .malformedMessage)
        assertRefused(try GuardIdentity.decode(Data(#"{"name":"Guard One"}"#.utf8)), .malformedMessage)
    }

    // MARK: The constructions, written out

    /// Every construction rebuilt here from its description in docs/J2-architecture.md, with the
    /// labels spelled out: a change to the wire format, a field or a label makes this test fail.
    func testConstructionsAreTheDocumentedOnes() throws {
        let phoneEphemeral = P256.KeyAgreement.PrivateKey(), stationEphemeral = P256.KeyAgreement.PrivateKey()
        let helloBytes = hello(key: phoneEphemeral)
        let body = HelloFields.encode(type: HelloFields.stationHelloType, ephemeralKey: stationEphemeral.publicKey,
                                      random: Data(repeating: 2, count: 16), now: now)

        // Hello: [version 1][type 1][ephemeral key 65][random 16][time in ms, big-endian 8].
        XCTAssertEqual(helloBytes, Data([1, 1]) + phoneEphemeral.publicKey.x963Representation
                       + Data(repeating: 1, count: 16) + Data(bigEndian: UInt64(1_800_000_000_000)))
        XCTAssertEqual(body.prefix(2), Data([1, 2]))

        // Transcript hash: SHA-256 over a label, the station's long-term key, the Hello, the StationHello body.
        let transcript = Handshake.transcriptHash(stationKey: stationKey.publicKey, hello: helloBytes, stationHelloBody: body)
        XCTAssertEqual(transcript, Data(SHA256.hash(data: Data("QRR1-TRANSCRIPT\u{0}".utf8)
            + stationKey.publicKey.x963Representation + helloBytes + body)))

        // What each side signs: its own label, then the transcript hash.
        XCTAssertEqual(Handshake.stationSigningInput(transcript), Data("QRR1-HANDSHAKE-STATION\u{0}".utf8) + transcript)
        XCTAssertEqual(Handshake.guardSigningInput(transcript), Data("QRR1-HANDSHAKE-GUARD\u{0}".utf8) + transcript)

        // Session secrets: ECDH, then HKDF-SHA256 with the transcript hash as salt and one label per output.
        let shared = try phoneEphemeral.sharedSecretFromKeyAgreement(with: stationEphemeral.publicKey)
        func hkdf(_ label: String, _ byteCount: Int) -> Data {
            bytes(shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(label.utf8),
                                                 outputByteCount: byteCount))
        }
        let secrets = try Handshake.sessionSecrets(ourKey: phoneEphemeral, theirKey: stationEphemeral.publicKey,
                                                   transcript: transcript)
        XCTAssertEqual(bytes(secrets.phoneToStation), hkdf("QRR1 key phone to station", 32))
        XCTAssertEqual(bytes(secrets.stationToPhone), hkdf("QRR1 key station to phone", 32))
        // The comparison code: 8 bytes read as a big-endian number, modulo 1,000,000, with leading zeros.
        let codeNumber = hkdf("QRR1 comparison code", 8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        XCTAssertEqual(secrets.comparisonCode, String(String(codeNumber % 1_000_000 + 1_000_000).dropFirst()))

        // Pairing proof: HMAC-SHA256, keyed with the pairing secret, over a label, the transcript hash
        // and the guard's public key.
        let secret = Data(repeating: 9, count: 16)
        let guardKey = P256.Signing.PrivateKey().publicKey.x963Representation
        XCTAssertEqual(PairingProof.make(secret: secret, transcript: transcript, guardKey: guardKey),
                       Data(HMAC<SHA256>.authenticationCode(
                           for: Data("QRR1-PAIRING-PROOF\u{0}".utf8) + transcript + guardKey, using: SymmetricKey(data: secret))))

        // A station message's signature covers a label, the transcript hash, the message number, the
        // type, the time and the body.
        XCTAssertEqual(StationMessage.signingInput(transcript: transcript, number: 5, kind: .scanChallenge,
                                                   millis: 1_800_000_000_000, body: Data([7, 7])),
                       Data("QRR1-STATION-MESSAGE\u{0}".utf8) + transcript + Data(bigEndian: UInt64(5)) + Data([3])
                       + Data(bigEndian: UInt64(1_800_000_000_000)) + Data([7, 7]))
    }

    // MARK: Labels

    /// Domain separation: every label is different, and no signed or MACed label is the start of another.
    func testEveryLabelIsDifferent() {
        let derivations = [Handshake.transcriptLabel, Handshake.phoneToStationLabel, Handshake.stationToPhoneLabel,
                           Handshake.comparisonCodeLabel]
        let signedOrMACed = [Handshake.stationSignatureLabel, Handshake.guardSignatureLabel, PairingProof.domain,
                             SignedScan.domain, CheckpointCode.domain]
        XCTAssertEqual(Set(derivations + signedOrMACed).count, derivations.count + signedOrMACed.count)
        for first in signedOrMACed {
            for second in signedOrMACed where first != second {
                XCTAssertFalse(second.starts(with: first))
            }
        }
    }
}
