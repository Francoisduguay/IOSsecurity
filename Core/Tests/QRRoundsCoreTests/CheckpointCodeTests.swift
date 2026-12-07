import XCTest
import CryptoKit
import QRRoundsCore

final class CheckpointCodeTests: XCTestCase {
    private let stationKey = P256.Signing.PrivateKey()

    /// A made-up checkpoint with a zone.
    private func entrance(serial: String = "0123456789abcdef", radius: Double = 50) throws -> Checkpoint {
        try Checkpoint(id: "CP-01", name: "Main entrance", serial: serial,
                       zone: CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: radius))
    }

    /// A code whose payload is `payload`, signed correctly by `key` (with the checkpoint label).
    private func signedCode(payload: Data, key: P256.Signing.PrivateKey) throws -> String {
        let signature = try key.signature(for: Data("QRR1-CHECKPOINT\u{0}".utf8) + payload)
        return CheckpointCode.prefix + payload.base64URLEncodedString() + "."
            + signature.rawRepresentation.base64URLEncodedString()
    }

    /// `code` with its payload replaced by `checkpoint`, keeping the original signature.
    private func swapPayload(of code: String, with checkpoint: Checkpoint) throws -> String {
        let parts = code.dropFirst(CheckpointCode.prefix.count).split(separator: ".")
        return CheckpointCode.prefix + (try JSONEncoder().encode(checkpoint)).base64URLEncodedString() + "."
            + String(parts[1])
    }

    private func assertRefused(_ code: String, _ expected: CheckpointCodeError,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try CheckpointCode.verify(code, stationKey: stationKey.publicKey),
                             file: file, line: line) { error in
            XCTAssertEqual(error as? CheckpointCodeError, expected, file: file, line: line)
        }
    }

    /// The whole checkpoint (ID, name, serial and zone) comes back out of the code.
    func testGenuineCodeIsAccepted() throws {
        let entrance = try entrance()
        let code = try CheckpointCode.make(for: entrance, signingKey: stationKey)
        XCTAssertTrue(code.hasPrefix("QRR1C."))
        XCTAssertEqual(try CheckpointCode.verify(code, stationKey: stationKey.publicKey), entrance)
    }

    /// Spoofing: a "fake Mac" with its own key prints a QR code for our checkpoint.
    func testCodeFromAnotherStationIsRejected() throws {
        let fakeStationKey = P256.Signing.PrivateKey()
        let fakeCode = try CheckpointCode.make(for: try entrance(), signingKey: fakeStationKey)
        assertRefused(fakeCode, .invalidSignature)
    }

    /// Tampering: someone edits the checkpoint inside the code but keeps the original signature.
    func testModifiedCodeIsRejected() throws {
        let code = try CheckpointCode.make(for: try entrance(), signingKey: stationKey)
        let parts = code.dropFirst(CheckpointCode.prefix.count).split(separator: ".")
        let payload = try XCTUnwrap(Data(base64URLEncoded: String(parts[0])))
        let edited = Data(String(decoding: payload, as: UTF8.self)
            .replacingOccurrences(of: "Main entrance", with: "Back door").utf8)
        let tamperedCode = CheckpointCode.prefix + edited.base64URLEncodedString() + "." + String(parts[1])
        assertRefused(tamperedCode, .invalidSignature)
    }

    /// Tampering: a bigger zone (so the code can be scanned from further away) breaks the signature.
    func testEditedZoneIsRejected() throws {
        let code = try CheckpointCode.make(for: try entrance(radius: 50), signingKey: stationKey)
        assertRefused(try swapPayload(of: code, with: try entrance(radius: 5_000)), .invalidSignature)
    }

    /// Tampering: the photo of an old code can't be "updated" with the new serial.
    func testEditedSerialIsRejected() throws {
        let oldCode = try CheckpointCode.make(for: try entrance(serial: "0123456789abcdef"), signingKey: stationKey)
        assertRefused(try swapPayload(of: oldCode, with: try entrance(serial: "fedcba9876543210")), .invalidSignature)
    }

    /// Domain separation: a signature over the bare payload, without the label, does not count.
    func testSignatureWithoutDomainLabelIsRejected() throws {
        let payload = try JSONEncoder().encode(try entrance())
        let signature = try stationKey.signature(for: payload)
        let code = CheckpointCode.prefix + payload.base64URLEncodedString() + "."
            + signature.rawRepresentation.base64URLEncodedString()
        assertRefused(code, .invalidSignature)
    }

    /// Other QR codes (a website, random text, a damaged or huge code) are not mistaken for checkpoints.
    func testOtherQRCodesAreRejected() {
        let samples = ["", "hello", "https://example.com", "QRR1C.", "QRR1C.abc", "QRR1C.a.b.c",
                       "QRR1C.abcd.efgh", String(repeating: "A", count: 5_000)]
        for text in samples {
            XCTAssertThrowsError(try CheckpointCode.verify(text, stationKey: stationKey.publicKey),
                                 "Accepted: \(text.prefix(20))")
        }
    }

    /// Signed by our station but breaking the rules (a station bug): still refused.
    func testStationSignedInvalidCheckpointIsRejected() throws {
        let payload = Data(#"{"id":"CP-01","name":"Gate\n2","serial":"0123456789abcdef"}"#.utf8)
        assertRefused(try signedCode(payload: payload, key: stationKey), .invalidCheckpoint)
    }

    /// A code printed before serials existed has no serial: it must be printed again.
    func testCodeWithoutSerialIsRejected() throws {
        let payload = Data(#"{"id":"CP-01","name":"Main entrance"}"#.utf8)
        assertRefused(try signedCode(payload: payload, key: stationKey), .notACheckpointCode)
    }

    /// The biggest checkpoint the rules allow still makes a code that is accepted (not cut by the size limit).
    func testLargestValidCheckpointFitsInACode() throws {
        let largest = try Checkpoint(id: String(repeating: "X", count: 32),
                                     name: String(repeating: "😀", count: 60), // 240 bytes
                                     serial: "0123456789abcdef",
                                     zone: CheckpointZone(latitude: -89.123456789012345,
                                                          longitude: -179.12345678901234,
                                                          radiusMeters: 4_999.999999999999))
        let code = try CheckpointCode.make(for: largest, signingKey: stationKey)
        XCTAssertEqual(try CheckpointCode.verify(code, stationKey: stationKey.publicKey), largest)
    }
}
