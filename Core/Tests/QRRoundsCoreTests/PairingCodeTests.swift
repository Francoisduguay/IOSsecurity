import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The pairing QR code (phone side) and the station's pairing offers.
final class PairingCodeTests: XCTestCase {
    private let stationKey = P256.Signing.PrivateKey()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeCode(name: String = "QR Rounds station", at time: Date? = nil) throws -> PairingCode {
        try PairingCode.make(stationKey: stationKey.publicKey, serviceName: name, now: time ?? now)
    }

    private func assertNotACode(_ text: String, _ message: String = "", line: UInt = #line) {
        XCTAssertThrowsError(try PairingCode.parse(text, now: now), message, line: line) { error in
            XCTAssertEqual(error as? PairingCodeError, .notAPairingCode, message, line: line)
        }
    }

    /// The code's text, with one of its four fields replaced.
    private func replacing(field index: Int, with value: String, in code: PairingCode) -> String {
        var parts = code.text.dropFirst(PairingCode.prefix.count).split(separator: ".").map(String.init)
        parts[index] = value
        return PairingCode.prefix + parts.joined(separator: ".")
    }

    // MARK: The code

    func testCodeRoundTrip() throws {
        let code = try makeCode()
        XCTAssertTrue(code.text.hasPrefix("QRR1P."))
        let parsed = try PairingCode.parse(code.text, now: now)
        XCTAssertEqual(parsed, code)
        XCTAssertEqual(parsed.stationKey.x963Representation, stationKey.publicKey.x963Representation)
        XCTAssertEqual(parsed.serviceName, "QR Rounds station")
        XCTAssertEqual(parsed.secret, code.secret)
        XCTAssertEqual(parsed.expiresAt, Date(timeIntervalSince1970: 1_800_000_300))
    }

    func testSecretsAreRandom() throws {
        let first = try makeCode(), second = try makeCode()
        XCTAssertEqual(first.secret.count, 16)
        XCTAssertNotEqual(first.secret, second.secret)
    }

    /// Even with the longest Bonjour name (63 bytes), the code stays small enough for a QR code.
    func testLongestCodeFits() throws {
        let code = try makeCode(name: String(repeating: "é", count: 31) + "x")
        XCTAssertLessThanOrEqual(code.text.utf8.count, PairingCode.maxLength)
        XCTAssertEqual(try PairingCode.parse(code.text, now: now), code)
    }

    /// Valid for 5 minutes, to the second; refused after.
    func testExpiry() throws {
        let code = try makeCode()
        XCTAssertNoThrow(try PairingCode.parse(code.text, now: now.addingTimeInterval(300)))
        XCTAssertThrowsError(try PairingCode.parse(code.text, now: now.addingTimeInterval(301))) { error in
            XCTAssertEqual(error as? PairingCodeError, .expired)
        }
    }

    /// The station never makes a code that lasts more than 5 minutes (plus 2 minutes of clock difference).
    func testExpiryTooFarAheadIsRefused() throws {
        let code = try makeCode()
        XCTAssertNoThrow(try PairingCode.parse(code.text, now: now.addingTimeInterval(-120)))
        assertNotACode(replacing(field: 3, with: "1800000421", in: code))
        assertNotACode(replacing(field: 3, with: "999999999999", in: code))
    }

    func testOtherTextIsRefused() throws {
        let code = try makeCode()
        let checkpointCode = try CheckpointCode.make(for: try Checkpoint(id: "CP-1", name: "Hall", serial: "0123456789abcdef"),
                                                     signingKey: stationKey)
        for text in ["", "QRR1P.", "hello", "https://example.com", checkpointCode, code.text + ".extra",
                     String(code.text.dropLast(12)), "qrr1p." + code.text.dropFirst(6),
                     code.text + String(repeating: "A", count: 400)] {
            assertNotACode(text, String(text.prefix(30)))
        }
    }

    /// Every field has an exact size or format.
    func testFieldsOfTheWrongSizeAreRefused() throws {
        let code = try makeCode()
        let otherKey = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        let cases: [(Int, String)] = [
            (0, Data(otherKey.dropLast()).base64URLEncodedString()),          // key: 64 bytes
            (0, (Data([4]) + Data(repeating: 0, count: 64)).base64URLEncodedString()), // not a point on the curve
            (0, "not*base64"),
            (1, ""),                                                            // empty name
            (1, Data(String(repeating: "a", count: 64).utf8).base64URLEncodedString()), // 64 bytes
            (1, Data("Station\n2".utf8).base64URLEncodedString()),              // control character
            (1, Data([0xFF, 0xFE]).base64URLEncodedString()),                   // not UTF-8
            (2, Data(repeating: 1, count: 15).base64URLEncodedString()),        // secret: 15 bytes
            (2, Data(repeating: 1, count: 17).base64URLEncodedString()),        // secret: 17 bytes
            (3, ""), (3, "-1800000300"), (3, "+1800000300"), (3, " 1800000300"), (3, "1800000300.5"), (3, "18000003000000"),
        ]
        for (field, value) in cases {
            assertNotACode(replacing(field: field, with: value, in: code), "field \(field): \(value)")
        }
    }

    func testServiceNameRules() {
        XCTAssertNoThrow(try makeCode(name: String(repeating: "a", count: 63)))
        for name in ["", "   ", String(repeating: "a", count: 64), "Station\u{202E}1", "Station\t1"] {
            XCTAssertThrowsError(try makeCode(name: name), name.debugDescription) { error in
                XCTAssertEqual(error as? PairingCodeError, .invalidServiceName)
            }
        }
    }

    func testEveryErrorHasASentence() {
        let errors: [PairingCodeError] = [.notAPairingCode, .expired, .invalidServiceName]
        XCTAssertEqual(Set(errors.map(\.description)).count, errors.count)
    }

    // MARK: The station's pairing offers

    private let transcript = Data(repeating: 0xAB, count: 32)
    private let guardKey = P256.Signing.PrivateKey().publicKey.x963Representation

    private func proof(for code: PairingCode, transcript: Data? = nil, guardKey: Data? = nil) -> Data {
        PairingProof.make(secret: code.secret, transcript: transcript ?? self.transcript, guardKey: guardKey ?? self.guardKey)
    }

    private func offer(_ offers: inout PairingOffers, at time: Date? = nil) -> PairingCode {
        offers.code(stationKey: stationKey.publicKey, serviceName: "QR Rounds station", now: time ?? now)
    }

    private func assertRedeem(_ offers: inout PairingOffers, _ proof: Data, at time: Date? = nil,
                              _ expected: LinkError, line: UInt = #line) {
        XCTAssertThrowsError(try offers.redeem(proof, transcript: transcript, guardKey: guardKey, now: time ?? now),
                             line: line) { error in
            XCTAssertEqual(error as? LinkError, expected, line: line)
        }
    }

    func testCodeStaysTheSameUntilItIsUsedOrExpires() {
        var offers = PairingOffers()
        let code = offer(&offers)
        XCTAssertEqual(offer(&offers, at: now.addingTimeInterval(300)), code)
        XCTAssertNotEqual(offer(&offers, at: now.addingTimeInterval(301)), code)
    }

    /// The secret works once, and the station shows a new code after the attempt.
    func testProofWorksOnce() throws {
        var offers = PairingOffers()
        let code = offer(&offers)
        XCTAssertNoThrow(try offers.redeem(proof(for: code), transcript: transcript, guardKey: guardKey, now: now))
        XCTAssertNil(offers.current)
        assertRedeem(&offers, proof(for: code), .pairingCodeUsed)
        XCTAssertNotEqual(offer(&offers), code)
    }

    /// A failed attempt uses the code up too: a photographed code is worth one try.
    func testFailedAttemptUsesTheCodeUp() {
        var offers = PairingOffers()
        let code = offer(&offers)
        assertRedeem(&offers, Data(repeating: 0, count: 32), .wrongPairingCode)
        assertRedeem(&offers, proof(for: code), .pairingCodeUsed)
    }

    func testExpiredCodeIsRefused() {
        var offers = PairingOffers()
        let code = offer(&offers)
        assertRedeem(&offers, proof(for: code), at: now.addingTimeInterval(301), .pairingCodeExpired)

        // A code replaced because it expired is refused as expired too.
        let old = offer(&offers)
        _ = offer(&offers, at: now.addingTimeInterval(400))
        assertRedeem(&offers, proof(for: old), at: now.addingTimeInterval(400), .pairingCodeExpired)
    }

    /// The proof is tied to one connection (the transcript) and to the key being paired.
    func testProofIsTiedToTheConnectionAndTheKey() {
        for wrongProof in [Data(repeating: 1, count: 32), Data(),
                           PairingProof.make(secret: Data(repeating: 9, count: 16), transcript: transcript, guardKey: guardKey)] {
            var offers = PairingOffers()
            _ = offer(&offers)
            assertRedeem(&offers, wrongProof, .wrongPairingCode)
        }
        for (otherTranscript, otherKey) in [(Data(repeating: 0xCD, count: 32), guardKey),
                                             (transcript, P256.Signing.PrivateKey().publicKey.x963Representation)] {
            var offers = PairingOffers()
            let code = offer(&offers)
            assertRedeem(&offers, proof(for: code, transcript: otherTranscript, guardKey: otherKey), .wrongPairingCode)
        }
    }

    /// Without a code on screen, nothing can pair.
    func testNoCodeShownMeansNoPairing() {
        var offers = PairingOffers()
        assertRedeem(&offers, Data(repeating: 0, count: 32), .wrongPairingCode)
    }

    func testMemoryStaysBounded() {
        var offers = PairingOffers()
        let first = offer(&offers)
        for _ in 0..<PairingOffers.retiredMemory {
            assertRedeem(&offers, Data(repeating: 0, count: 32), .wrongPairingCode)
            _ = offer(&offers)
        }
        assertRedeem(&offers, proof(for: first), .wrongPairingCode)
    }
}

/// The station's list of paired phones.
final class PairedGuardsTests: XCTestCase {
    func testAddFindRemove() throws {
        var guards = PairedGuards()
        let key = P256.Signing.PrivateKey().publicKey
        let record = try GuardRecord(name: "Guard One", publicKey: key)
        try guards.add(record)
        XCTAssertEqual(guards.record(id: key.x963Representation), record)
        XCTAssertEqual(try guards.remove(id: key.x963Representation), record)
        XCTAssertNil(guards.record(id: key.x963Representation))
        XCTAssertEqual(guards.all, [])
    }

    func testSamePhoneCannotBeAddedTwice() throws {
        var guards = PairedGuards()
        let key = P256.Signing.PrivateKey().publicKey
        try guards.add(try GuardRecord(name: "Guard One", publicKey: key))
        XCTAssertThrowsError(try guards.add(try GuardRecord(name: "Another name", publicKey: key))) { error in
            XCTAssertEqual(error as? PairedGuardsError, .alreadyPaired)
        }
    }

    func testRemovingAnUnknownPhoneIsRefused() {
        var guards = PairedGuards()
        XCTAssertThrowsError(try guards.remove(id: Data(repeating: 4, count: 65))) { error in
            XCTAssertEqual(error as? PairedGuardsError, .unknownGuard)
        }
    }

    /// Guard names come from the network: same rules as checkpoint names.
    func testGuardNameRules() {
        let key = P256.Signing.PrivateKey().publicKey
        XCTAssertNoThrow(try GuardRecord(name: String(repeating: "a", count: 60), publicKey: key))
        for name in ["", "  ", String(repeating: "a", count: 61), "Guard\n1", "Guard\u{200B}1",
                     "a" + String(repeating: "\u{0301}", count: 150)] {
            XCTAssertThrowsError(try GuardRecord(name: name, publicKey: key), name.debugDescription) { error in
                XCTAssertEqual(error as? PairedGuardsError, .invalidName)
            }
        }
    }

    func testEveryErrorHasASentence() {
        let errors: [PairedGuardsError] = [.invalidName, .alreadyPaired, .unknownGuard]
        XCTAssertEqual(Set(errors.map(\.description)).count, errors.count)
    }
}
