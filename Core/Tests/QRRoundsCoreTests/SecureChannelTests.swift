import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The encrypted channel, and the message envelopes inside it. The full link runs in `SecureLinkTests`.
final class SecureChannelTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let transcript = Data(repeating: 0x5A, count: 32)
    private let phoneToStation = SymmetricKey(size: .bits256)
    private let stationToPhone = SymmetricKey(size: .bits256)
    private let stationKey = P256.Signing.PrivateKey()

    /// The two ends of one connection.
    private func channels(transcript: Data? = nil) -> (phone: SecureChannel, station: SecureChannel) {
        let transcript = transcript ?? self.transcript
        return (SecureChannel(transcript: transcript, sendKey: phoneToStation, receiveKey: stationToPhone),
                SecureChannel(transcript: transcript, sendKey: stationToPhone, receiveKey: phoneToStation))
    }

    private func assertRefused(_ expression: @autoclosure () throws -> Any, _ expected: LinkError,
                               _ message: String = "", line: UInt = #line) {
        XCTAssertThrowsError(try expression(), message, line: line) { error in
            XCTAssertEqual(error as? LinkError, expected, message, line: line)
        }
    }

    // MARK: Channel

    func testMessagesArriveInOrder() throws {
        var (phone, station) = channels()
        for (index, text) in ["one", "two", "three"].enumerated() {
            let frame = try phone.seal(Data(text.utf8))
            let opened = try station.open(frame)
            XCTAssertEqual(opened.number, UInt64(index))
            XCTAssertEqual(opened.plaintext, Data(text.utf8))
        }
        let answer = try station.seal(Data("ok".utf8))
        XCTAssertEqual(try phone.open(answer).plaintext, Data("ok".utf8))
    }

    /// The nonce is the message number padded with zeros, and the frame starts with the number.
    func testNonceIsTheMessageNumber() throws {
        let nonce = try SecureChannel.nonce(0x0102)
        XCTAssertEqual(nonce.withUnsafeBytes { Data($0) }, Data([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2]))
        var (phone, _) = channels()
        let first = try phone.seal(Data("same".utf8)), second = try phone.seal(Data("same".utf8))
        XCTAssertEqual(first.prefix(8), Data(bigEndian: UInt64(0)))
        XCTAssertEqual(second.prefix(8), Data(bigEndian: UInt64(1)))
        // Same text, new nonce: the ciphertexts differ.
        XCTAssertNotEqual(first.dropFirst(8), second.dropFirst(8))
    }

    func testReplayedMessageIsRefused() throws {
        var (phone, station) = channels()
        let frame = try phone.seal(Data("scan".utf8))
        _ = try station.open(frame)
        assertRefused(try station.open(frame), .replayedMessage)
    }

    /// A dropped or reordered message is detected: only the next number is accepted.
    func testMissingOrReorderedMessageIsRefused() throws {
        var (phone, station) = channels()
        _ = try phone.seal(Data("first".utf8))
        let second = try phone.seal(Data("second".utf8))
        assertRefused(try station.open(second), .missingMessage)
    }

    func testModifiedMessageIsRefused() throws {
        var (phone, _) = channels()
        let frame = try phone.seal(Data("scan accepted".utf8))
        for index in 8..<frame.count {
            var (_, station) = channels()
            var changed = frame
            changed[index] ^= 0x01
            assertRefused(try station.open(changed), .tamperedMessage, "byte \(index)")
        }
        var (_, station) = channels()
        var renumbered = frame
        renumbered[7] = 1
        assertRefused(try station.open(renumbered), .missingMessage)
        assertRefused(try station.open(frame.prefix(23)), .malformedMessage)
    }

    /// A message made for another connection doesn't open: other keys, or another transcript.
    func testMessageFromAnotherConnectionIsRefused() throws {
        var other = SecureChannel(transcript: transcript, sendKey: SymmetricKey(size: .bits256),
                                  receiveKey: SymmetricKey(size: .bits256))
        var (_, station) = channels()
        assertRefused(try station.open(try other.seal(Data("scan".utf8))), .tamperedMessage)

        var (phone, _) = channels()
        var (_, otherTranscriptStation) = channels(transcript: Data(repeating: 0x5B, count: 32))
        assertRefused(try otherTranscriptStation.open(try phone.seal(Data("scan".utf8))), .tamperedMessage)
    }

    /// Each direction has its own key: a phone's message sent back to the phone doesn't open.
    func testReflectedMessageIsRefused() throws {
        var (phone, _) = channels()
        let frame = try phone.seal(Data("scan".utf8))
        assertRefused(try phone.open(frame), .tamperedMessage)
    }

    // MARK: Station messages

    private func stationPlaintext(_ message: StationMessage, number: UInt64 = 0, key: P256.Signing.PrivateKey? = nil,
                                  at time: Date? = nil) throws -> Data {
        try message.plaintext(number: number, transcript: transcript, stationKey: key ?? stationKey, now: time ?? now)
    }

    private func read(_ plaintext: Data, number: UInt64 = 0, transcript: Data? = nil) throws -> StationMessage {
        try StationMessage.read(plaintext, number: number, transcript: transcript ?? self.transcript,
                                stationKey: stationKey.publicKey, now: now)
    }

    func testStationMessagesRoundTrip() throws {
        let result = ScanResultMessage(accepted: true, message: "Accepted: Main entrance.",
                                       nextChallenge: Data(repeating: 3, count: 16))
        for message in [StationMessage.pairingApproved, .pairingRejected, .scanChallenge(Data(repeating: 4, count: 16)),
                        .scanResult(result)] {
            XCTAssertEqual(try read(try stationPlaintext(message, number: 7), number: 7), message)
        }
    }

    /// The signature is checked with the key pinned at pairing.
    func testMessageSignedWithAnotherKeyIsRefused() throws {
        let forged = try stationPlaintext(.pairingApproved, key: P256.Signing.PrivateKey())
        assertRefused(try read(forged), .badMessageSignature)
    }

    /// A signed message is only valid at its place: another number or another connection breaks the signature.
    func testSignatureCoversTheNumberAndTheConnection() throws {
        let plaintext = try stationPlaintext(.scanChallenge(Data(repeating: 4, count: 16)), number: 2)
        assertRefused(try read(plaintext, number: 3), .badMessageSignature)
        assertRefused(try read(plaintext, number: 2, transcript: Data(repeating: 1, count: 32)), .badMessageSignature)
        var otherType = plaintext
        otherType[0] = StationMessage.Kind.pairingApproved.rawValue
        assertRefused(try read(otherType, number: 2), .badMessageSignature)
        var otherBody = plaintext
        otherBody[otherBody.count - 1] ^= 1
        assertRefused(try read(otherBody, number: 2), .badMessageSignature)
        // The time too: 1 ms off is still inside the window, but no longer signed.
        var otherTime = plaintext
        otherTime[8] ^= 1
        assertRefused(try read(otherTime, number: 2), .badMessageSignature)
    }

    func testStationMessageTimeWindow() throws {
        XCTAssertNoThrow(try read(try stationPlaintext(.pairingApproved, at: now.addingTimeInterval(120))))
        assertRefused(try read(try stationPlaintext(.pairingApproved, at: now.addingTimeInterval(-121))), .staleTimestamp)
        assertRefused(try read(try stationPlaintext(.pairingApproved, at: now.addingTimeInterval(121))), .staleTimestamp)
    }

    /// Bodies of the wrong size, even correctly signed, are refused.
    func testStationMessageBodiesAreChecked() throws {
        assertRefused(try read(try stationPlaintext(.scanChallenge(Data(repeating: 4, count: 15)))), .malformedMessage)
        let tooLong = ScanResultMessage(accepted: false,
                                        message: String(repeating: "a", count: ScanResultMessage.maxMessageBytes + 1),
                                        nextChallenge: Data(repeating: 1, count: 16))
        assertRefused(try read(try stationPlaintext(.scanResult(tooLong))), .malformedMessage)
        let wrongChallenge = ScanResultMessage(accepted: true, message: "ok", nextChallenge: Data(repeating: 1, count: 17))
        assertRefused(try read(try stationPlaintext(.scanResult(wrongChallenge))), .malformedMessage)
        let approved = try stationPlaintext(.pairingApproved)
        assertRefused(try read(approved.prefix(StationMessage.headerSize - 1)), .malformedMessage)
        var unknownType = approved
        unknownType[0] = 99
        assertRefused(try read(unknownType), .malformedMessage)
        // "Approved" and "rejected" have no body: one byte more, even correctly signed, is refused.
        for kind in [StationMessage.Kind.pairingApproved, .pairingRejected] {
            let millis = Handshake.millis(now), body = Data([0])
            let signature = try stationKey.signature(for: StationMessage.signingInput(
                transcript: transcript, number: 0, kind: kind, millis: millis, body: body))
            let plaintext = Data([kind.rawValue]) + Data(bigEndian: UInt64(bitPattern: millis))
                + signature.rawRepresentation + body
            assertRefused(try read(plaintext), .malformedMessage)
        }
    }

    // MARK: Phone messages

    func testPhoneMessagesRoundTrip() throws {
        let guardKey = P256.Signing.PrivateKey()
        let identity = GuardIdentity(name: "Guard One", guardKey: guardKey.publicKey,
                                     signature: try guardKey.signature(for: Data("x".utf8)), pairingProof: nil)
        guard case .identity(let decoded) = try PhoneMessage.read(try PhoneMessage.identity(identity).plaintext()) else {
            return XCTFail("not an identity")
        }
        XCTAssertEqual(decoded.name, "Guard One")

        let scan = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 64))
        guard case .scan(let decodedScan) = try PhoneMessage.read(try PhoneMessage.scan(scan).plaintext()) else {
            return XCTFail("not a scan")
        }
        XCTAssertEqual(decodedScan, scan)
    }

    func testPhoneMessagesAreChecked() throws {
        assertRefused(try PhoneMessage.read(Data()), .malformedMessage)
        assertRefused(try PhoneMessage.read(Data([99]) + Data("{}".utf8)), .malformedMessage)
        assertRefused(try PhoneMessage.read(Data([2]) + Data("not json".utf8)), .malformedMessage)
        let oversized = SignedScan(report: Data(repeating: 0x20, count: SignedScan.maxReportSize + 1),
                                   signature: Data(repeating: 1, count: 64))
        assertRefused(try PhoneMessage.read(try PhoneMessage.scan(oversized).plaintext()), .malformedMessage)
        let shortSignature = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 63))
        assertRefused(try PhoneMessage.read(try PhoneMessage.scan(shortSignature).plaintext()), .malformedMessage)
    }

    func testStationMessageLabelIsItsOwn() {
        let others = [Handshake.stationSignatureLabel, Handshake.guardSignatureLabel, PairingProof.domain,
                      SignedScan.domain, CheckpointCode.domain]
        XCTAssertFalse(others.contains(StationMessage.label))
        XCTAssertFalse(others.contains { StationMessage.label.starts(with: $0) || $0.starts(with: StationMessage.label) })
    }
}
