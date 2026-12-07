import XCTest
import CryptoKit
import QRRoundsCore

/// Station side: every way a scan can be refused, and the scans that must be accepted.
/// Checks 5 and 6 (registry and zone) are in `ScanVerifierZoneTests`.
final class ScanVerifierTests: XCTestCase {
    private static let office = GeoFix(latitude: 48.8566, longitude: 2.3522, accuracyMeters: 8)
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private lazy var station = TestStation(clock: clock)
    private let phone = SoftwareSigner()

    override func setUpWithError() throws {
        try station.registry.add(name: "Main entrance")
    }

    /// The station's checkpoint, without a zone.
    private func entrance() throws -> Checkpoint {
        try XCTUnwrap(station.registry.checkpoint(id: "CP-1"))
    }

    private func entranceCode() throws -> String {
        try station.code(for: entrance())
    }

    /// An honest phone: gets a fresh challenge from the station, then scans the entrance's genuine code.
    private func scan(counter: UInt64, location: GeoFix? = office, at time: Date? = nil,
                      by signer: SoftwareSigner? = nil) throws -> SignedScan {
        let signer = signer ?? phone
        let draft = try ScanDraft.make(checkpointCode: entranceCode(), stationKey: station.key.publicKey,
                                       challenge: station.challenge(for: signer), location: location,
                                       counter: counter, now: time ?? clock.now)
        return try draft.signed(with: signer)
    }

    /// A report as a hacked phone can build it: genuine unless told otherwise, dated now.
    private func report(counter: UInt64, challenge: Data?, code: String? = nil, nonce: Data? = nil,
                        version: Int = ScanReport.currentVersion) throws -> ScanReport {
        ScanReport(version: version, checkpointCode: try code ?? entranceCode(), scannedAtMillis: clock.millis,
                   location: Self.office, nonce: nonce ?? Data((0..<16).map { _ in UInt8.random(in: 0...255) }),
                   counter: counter, challenge: challenge)
    }

    /// A genuine-looking code for our checkpoint, signed by a fake station.
    private func fakeCode() throws -> String {
        try CheckpointCode.make(for: entrance(), signingKey: P256.Signing.PrivateKey())
    }

    // MARK: Accepted

    func testGenuineScanIsAccepted() throws {
        let result = try XCTUnwrap(accepted(station.verify(try scan(counter: 1), from: phone)))
        XCTAssertEqual(result.checkpoint, try entrance())
        XCTAssertEqual(result.report.location, Self.office)
        XCTAssertEqual(result.warnings, [])
    }

    func testScanWithoutGPSIsAcceptedWithWarning() throws {
        let result = try XCTUnwrap(accepted(station.verify(try scan(counter: 1, location: nil), from: phone)))
        XCTAssertEqual(result.warnings, [.noLocation])
    }

    /// Scans 2 and 3 never arrived: scan 4 is accepted, and the log says 2 are missing.
    func testCounterGapIsAcceptedWithWarning() throws {
        XCTAssertNotNil(accepted(station.verify(try scan(counter: 1), from: phone)))
        let result = try XCTUnwrap(accepted(station.verify(try scan(counter: 4), from: phone)))
        XCTAssertEqual(result.warnings, [.skippedCounters(2)])
    }

    /// Each phone has its own counter: phone B's scan 1 is not a replay of phone A's scan 1.
    func testTwoPhonesKeepSeparateCounters() throws {
        let phoneB = SoftwareSigner()
        XCTAssertNotNil(accepted(station.verify(try scan(counter: 1), from: phone)))
        XCTAssertNotNil(accepted(station.verify(try scan(counter: 1, by: phoneB), from: phoneB)))
        XCTAssertNotNil(accepted(station.verify(try scan(counter: 2), from: phone)))
        XCTAssertEqual(rejection(station.verify(try scan(counter: 1, by: phoneB), from: phoneB)), .counterRollback)
    }

    // MARK: Tampering and spoofing

    /// Tampering: the GPS position is moved after signing, the signature is kept.
    func testReportChangedAfterSigningIsRejected() throws {
        let genuine = try scan(counter: 1)
        let report = try JSONDecoder().decode(ScanReport.self, from: genuine.report)
        let moved = ScanReport(checkpointCode: report.checkpointCode, scannedAtMillis: report.scannedAtMillis,
                               location: GeoFix(latitude: 48.9000, longitude: 2.3522, accuracyMeters: 8),
                               nonce: report.nonce, counter: report.counter, challenge: report.challenge)
        let tampered = SignedScan(report: try JSONEncoder().encode(moved), signature: genuine.signature)
        XCTAssertEqual(rejection(station.verify(tampered, from: phone)), .badSignature)
    }

    /// Tampering: a fresh challenge is swapped into a recorded scan; the signature no longer matches.
    func testChallengeChangedAfterSigningIsRejected() throws {
        let genuine = try scan(counter: 1)
        let report = try JSONDecoder().decode(ScanReport.self, from: genuine.report)
        let swapped = ScanReport(checkpointCode: report.checkpointCode, scannedAtMillis: report.scannedAtMillis,
                                 location: report.location, nonce: report.nonce, counter: report.counter,
                                 challenge: station.challenge(for: phone))
        let tampered = SignedScan(report: try JSONEncoder().encode(swapped), signature: genuine.signature)
        XCTAssertEqual(rejection(station.verify(tampered, from: phone)), .badSignature)
    }

    /// Spoofing: a colleague's phone signs the scan, but it is sent as this guard's scan.
    func testScanSignedByAnotherPhoneIsRejected() throws {
        let otherPhone = SoftwareSigner()
        XCTAssertEqual(rejection(station.verify(try scan(counter: 1, by: otherPhone), from: phone)), .badSignature)
    }

    /// Domain separation: a signature over the bare report, without the "QRR1-SCAN" label, does not count.
    func testSignatureWithoutScanLabelIsRejected() throws {
        let bytes = try JSONEncoder().encode(try report(counter: 1, challenge: station.challenge(for: phone)))
        let unlabeled = SignedScan(report: bytes, signature: try phone.signature(for: bytes))
        XCTAssertEqual(rejection(station.verify(unlabeled, from: phone)), .badSignature)
    }

    /// A hacked phone skips its own QR check and signs a scan of a fake checkpoint code.
    func testHackedPhoneWithFakeCheckpointIsRejected() throws {
        let forged = try phone.hackedSign(try report(counter: 1, challenge: station.challenge(for: phone),
                                                     code: fakeCode()))
        XCTAssertEqual(rejection(station.verify(forged, from: phone)), .forgedCheckpoint)
    }

    /// A refused scan is still used up: sending the same bytes again does not get a second try.
    func testRefusedScanCannotBeRetried() throws {
        let forged = try phone.hackedSign(try report(counter: 1, challenge: station.challenge(for: phone),
                                                     code: fakeCode()))
        XCTAssertEqual(rejection(station.verify(forged, from: phone)), .forgedCheckpoint)
        XCTAssertEqual(rejection(station.verify(forged, from: phone)), .replayedNonce)
    }

    // MARK: Malformed reports

    func testImpossibleLatitudeIsRejected() throws {
        let badGPS = GeoFix(latitude: 200, longitude: 2.3522, accuracyMeters: 8)
        XCTAssertEqual(rejection(station.verify(try scan(counter: 1, location: badGPS), from: phone)), .malformedReport)
    }

    /// Unknown versions are refused, and so is version 1 (from before challenges existed).
    func testUnknownVersionIsRejected() throws {
        for version in [ScanReport.currentVersion + 1, 1, 0] {
            let scan = try phone.hackedSign(try report(counter: 1, challenge: station.challenge(for: phone),
                                                       version: version))
            XCTAssertEqual(rejection(station.verify(scan, from: phone)), .malformedReport, "version \(version)")
        }
    }

    /// Input sizes are checked: the nonce and the challenge are exactly 16 bytes.
    func testRandomFieldsOfTheWrongSizeAreRejected() throws {
        for nonce in [Data(), Data(repeating: 1, count: 8), Data(repeating: 1, count: 17)] {
            let scan = try phone.hackedSign(try report(counter: 1, challenge: station.challenge(for: phone),
                                                       nonce: nonce))
            XCTAssertEqual(rejection(station.verify(scan, from: phone)), .malformedReport, "nonce: \(nonce.count) bytes")
        }
        for challenge in [Data(), Data(repeating: 1, count: 15), Data(repeating: 1, count: 4_096)] {
            let scan = try phone.hackedSign(try report(counter: 1, challenge: challenge))
            XCTAssertEqual(rejection(station.verify(scan, from: phone)), .malformedReport,
                           "challenge: \(challenge.count) bytes")
        }
    }

    /// Size limit, checked before the signature: 4,096 bytes pass (here a genuine report padded with
    /// spaces, which JSON allows), 4,097 bytes are refused.
    func testOversizedReportIsRejected() throws {
        func padded(to size: Int, counter: UInt64) throws -> SignedScan {
            var bytes = try JSONEncoder().encode(try report(counter: counter, challenge: station.challenge(for: phone)))
            bytes.append(contentsOf: Array(repeating: UInt8(ascii: " "), count: size - bytes.count))
            return SignedScan(report: bytes, signature: try phone.signature(for: Data("QRR1-SCAN\u{0}".utf8) + bytes))
        }
        XCTAssertNotNil(accepted(station.verify(try padded(to: 4_096, counter: 1), from: phone)))
        XCTAssertEqual(rejection(station.verify(try padded(to: 4_097, counter: 2), from: phone)), .malformedReport)
    }

    // MARK: Replay

    func testSameScanTwiceIsRejected() throws {
        let once = try scan(counter: 1)
        XCTAssertNotNil(accepted(station.verify(once, from: phone)))
        XCTAssertEqual(rejection(station.verify(once, from: phone)), .replayedNonce)
    }

    func testCounterNotIncreasingIsRejected() throws {
        XCTAssertNotNil(accepted(station.verify(try scan(counter: 5), from: phone)))
        XCTAssertEqual(rejection(station.verify(try scan(counter: 5), from: phone)), .counterRollback)
        XCTAssertEqual(rejection(station.verify(try scan(counter: 3), from: phone)), .counterRollback)
    }

    func testTenMinuteOldScanIsRejected() throws {
        let old = try scan(counter: 1, at: clock.now.addingTimeInterval(-600))
        XCTAssertEqual(rejection(station.verify(old, from: phone)), .staleTimestamp)
    }

    func testScanDatedInTheFutureIsRejected() throws {
        let future = try scan(counter: 1, at: clock.now.addingTimeInterval(600))
        XCTAssertEqual(rejection(station.verify(future, from: phone)), .staleTimestamp)
    }

    // MARK: Challenge-response (slide 18)

    func testScanWithoutChallengeIsRejected() throws {
        _ = station.challenge(for: phone)
        let scan = try phone.hackedSign(try report(counter: 1, challenge: nil))
        XCTAssertEqual(rejection(station.verify(scan, from: phone)), .missingChallenge)
    }

    /// A scan prepared in advance can't know the challenge.
    func testMadeUpChallengeIsRejected() throws {
        _ = station.challenge(for: phone)
        let scan = try phone.hackedSign(try report(counter: 1, challenge: Data(repeating: 42, count: 16)))
        XCTAssertEqual(rejection(station.verify(scan, from: phone)), .unknownChallenge)
    }

    /// Single use: a new scan (new nonce, next counter) answering an already answered challenge is refused.
    func testChallengeCannotBeReused() throws {
        let challenge = station.challenge(for: phone)
        XCTAssertNotNil(accepted(station.verify(try phone.hackedSign(try report(counter: 1, challenge: challenge)),
                                                from: phone)))
        let again = try phone.hackedSign(try report(counter: 2, challenge: challenge))
        XCTAssertEqual(rejection(station.verify(again, from: phone)), .usedChallenge)
    }

    /// Valid for 5 minutes: at exactly 300 s the scan counts, after that it does not.
    func testChallengeExpiresAfterFiveMinutes() throws {
        let onTime = station.challenge(for: phone)
        clock.advance(by: 300)
        XCTAssertNotNil(accepted(station.verify(try phone.hackedSign(try report(counter: 1, challenge: onTime)),
                                                from: phone)))

        let late = station.challenge(for: phone)
        clock.advance(by: 301)
        let scan = try phone.hackedSign(try report(counter: 2, challenge: late))
        XCTAssertEqual(rejection(station.verify(scan, from: phone)), .expiredChallenge)
    }

    /// A challenge sent to phone B can't be used by phone A, and B's copy is cancelled (it leaked).
    func testChallengeOfAnotherPhoneIsRejected() throws {
        let phoneB = SoftwareSigner()
        let challengeOfB = station.challenge(for: phoneB)
        let scanByA = try phone.hackedSign(try report(counter: 1, challenge: challengeOfB))
        XCTAssertEqual(rejection(station.verify(scanByA, from: phone)), .challengeForAnotherPhone)
        let scanByB = try phoneB.hackedSign(try report(counter: 1, challenge: challengeOfB))
        XCTAssertEqual(rejection(station.verify(scanByB, from: phoneB)), .usedChallenge)
    }

    /// One outstanding challenge per phone: once a newer one is issued, the old one is refused.
    func testReplacedChallengeIsRejected() throws {
        let old = station.challenge(for: phone)
        let new = station.challenge(for: phone)
        let withOld = try phone.hackedSign(try report(counter: 1, challenge: old))
        XCTAssertEqual(rejection(station.verify(withOld, from: phone)), .replacedChallenge)
        let withNew = try phone.hackedSign(try report(counter: 2, challenge: new))
        XCTAssertNotNil(accepted(station.verify(withNew, from: phone)))
    }

    /// Used up as soon as a correctly signed scan presents it, even if a later check refuses the scan.
    func testChallengeIsUsedUpEvenIfALaterCheckFails() throws {
        let challenge = station.challenge(for: phone)
        let forged = try phone.hackedSign(try report(counter: 1, challenge: challenge, code: fakeCode()))
        XCTAssertEqual(rejection(station.verify(forged, from: phone)), .forgedCheckpoint)
        let genuine = try phone.hackedSign(try report(counter: 2, challenge: challenge))
        XCTAssertEqual(rejection(station.verify(genuine, from: phone)), .usedChallenge)
    }

    /// The other way round: when the challenge is refused, the nonce and the counter are still used up.
    func testNonceIsUsedUpEvenIfTheChallengeFails() throws {
        let nonce = Data(repeating: 9, count: 16)
        let unanswered = try phone.hackedSign(try report(counter: 1, challenge: Data(repeating: 42, count: 16),
                                                         nonce: nonce))
        XCTAssertEqual(rejection(station.verify(unanswered, from: phone)), .unknownChallenge)
        let retry = try phone.hackedSign(try report(counter: 1, challenge: station.challenge(for: phone), nonce: nonce))
        XCTAssertEqual(rejection(station.verify(retry, from: phone)), .replayedNonce)
    }

    /// Checks 1 and 2 change nothing: someone without the guard's key can't use up the guard's
    /// challenge, and neither can a report that is not even well formed.
    func testRefusalBeforeCheck3DoesNotUseUpTheChallenge() throws {
        let challenge = station.challenge(for: phone)
        let byAttacker = try SoftwareSigner().hackedSign(try report(counter: 1, challenge: challenge))
        XCTAssertEqual(rejection(station.verify(byAttacker, from: phone)), .badSignature)
        let malformed = try phone.hackedSign(try report(counter: 1, challenge: challenge, version: 99))
        XCTAssertEqual(rejection(station.verify(malformed, from: phone)), .malformedReport)

        let honest = try ScanDraft.make(checkpointCode: entranceCode(), stationKey: station.key.publicKey,
                                        challenge: challenge, location: Self.office, counter: 1, now: clock.now)
        XCTAssertNotNil(accepted(station.verify(try honest.signed(with: phone), from: phone)))
    }

    // MARK: Order of the checks

    /// The reason reported is the first check that fails (5 before 6 is in `ScanVerifierZoneTests`).
    func testChecksRunInOrder() throws {
        let used = station.challenge(for: phone)
        XCTAssertNotNil(accepted(station.verify(try phone.hackedSign(try report(counter: 1, challenge: used)),
                                                from: phone)))

        // The size before the signature: a huge report, signed by someone else.
        let huge = Data(repeating: UInt8(ascii: " "), count: 100_000)
        let hugeScan = SignedScan(report: huge,
                                  signature: try SoftwareSigner().signature(for: Data("QRR1-SCAN\u{0}".utf8) + huge))
        XCTAssertEqual(rejection(station.verify(hugeScan, from: phone)), .malformedReport)
        // 1 before 2: an unreadable report, signed by someone else.
        let garbage = Data("not json".utf8)
        let unreadable = SignedScan(report: garbage,
                                    signature: try SoftwareSigner().signature(for: Data("QRR1-SCAN\u{0}".utf8) + garbage))
        XCTAssertEqual(rejection(station.verify(unreadable, from: phone)), .badSignature)
        // 2 before 3: an old version that also reuses a challenge.
        let oldVersion = try phone.hackedSign(try report(counter: 2, challenge: used, version: 1))
        XCTAssertEqual(rejection(station.verify(oldVersion, from: phone)), .malformedReport)
        // 3 before 4: a reused challenge and a fake checkpoint code.
        let reusedAndFake = try phone.hackedSign(try report(counter: 3, challenge: used, code: fakeCode()))
        XCTAssertEqual(rejection(station.verify(reusedAndFake, from: phone)), .usedChallenge)
        // 4 before 5: a fake code for a checkpoint this station does not have.
        let roof = try Checkpoint(id: "CP-9", name: "Roof access", serial: "0123456789abcdef")
        let fakeRoof = try CheckpointCode.make(for: roof, signingKey: P256.Signing.PrivateKey())
        let fakeAndUnknown = try phone.hackedSign(try report(counter: 4, challenge: station.challenge(for: phone),
                                                             code: fakeRoof))
        XCTAssertEqual(rejection(station.verify(fakeAndUnknown, from: phone)), .forgedCheckpoint)
    }

    // MARK: Round log

    func testEveryRejectionHasItsOwnSentence() {
        let all: [ScanRejection] = [.badSignature, .malformedReport, .staleTimestamp, .replayedNonce,
                                    .counterRollback, .missingChallenge, .unknownChallenge, .expiredChallenge,
                                    .usedChallenge, .replacedChallenge, .challengeForAnotherPhone, .forgedCheckpoint,
                                    .deletedCheckpoint, .outdatedCheckpointCode, .noLocationInZone,
                                    .outsideZone(distanceMeters: 1_250, allowedMeters: 110)]
        for reason in all {
            XCTAssertTrue(reason.description.hasPrefix("Refused: "), "\(reason)")
            XCTAssertTrue(reason.description.hasSuffix("."), "\(reason)")
        }
        XCTAssertEqual(Set(all.map(\.description)).count, all.count, "Two reasons share a sentence")
        XCTAssertTrue(ScanWarning.lowAccuracy.description.hasSuffix("."))
    }
}
