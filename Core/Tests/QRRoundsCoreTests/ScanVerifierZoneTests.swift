import XCTest
import CryptoKit
import QRRoundsCore

/// Station side: check 5 (the checkpoint is in the registry, with its current serial) and check 6
/// (the zone). Positions are made up, a known distance north of `TestSite`.
final class ScanVerifierZoneTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private lazy var station = TestStation(clock: clock)
    private let phone = SoftwareSigner()
    private var counter: UInt64 = 0

    /// An honest phone scans `code` (by default the checkpoint's current code) at `location`.
    private func scan(_ checkpoint: Checkpoint, at location: GeoFix?, code: String? = nil,
                      challenge: Data? = nil) throws -> ScanVerdict {
        counter += 1
        let draft = try ScanDraft.make(checkpointCode: code ?? station.code(for: checkpoint),
                                       stationKey: station.key.publicKey,
                                       challenge: challenge ?? station.challenge(for: phone),
                                       location: location, counter: counter, now: clock.now)
        return station.verify(try draft.signed(with: phone), from: phone)
    }

    /// A checkpoint whose zone is a circle of `radius` meters around the site.
    private func addGate(radius: Double = 100) throws -> Checkpoint {
        try station.registry.add(name: "Back gate", zone: TestSite.zone(radius: radius))
    }

    private func north(_ meters: Double, accuracy: Double = 0) -> GeoFix {
        TestSite.fix(metersNorth: meters, accuracy: accuracy)
    }

    // MARK: Check 5: in the registry, with the current serial

    /// An old printed or photographed code stops working once the checkpoint is regenerated.
    func testOldCodeAfterRegenerationIsRejected() throws {
        let gate = try addGate()
        let oldCode = try station.code(for: gate)
        let renewed = try station.registry.regenerate(id: gate.id)
        XCTAssertEqual(rejection(try scan(renewed, at: north(10), code: oldCode)), .outdatedCheckpointCode)
        XCTAssertNotNil(accepted(try scan(renewed, at: north(10))))
    }

    func testDeletedCheckpointIsRejected() throws {
        let gate = try addGate()
        let code = try station.code(for: gate)
        try station.registry.remove(id: gate.id)
        XCTAssertEqual(rejection(try scan(gate, at: north(10), code: code)), .deletedCheckpoint)
    }

    /// Spoofing: a fake Mac prints its own "CP-1" with a huge zone. The phone refuses the code before
    /// Face ID; a hacked phone that signs it anyway is refused by the station.
    func testCodeFromAnotherStationIsRejected() throws {
        let gate = try addGate()
        let fakeStation = TestStation(clock: clock)
        let fakeGate = try fakeStation.registry.add(name: "Back gate", zone: TestSite.zone(radius: 5_000))
        XCTAssertEqual(fakeGate.id, gate.id)
        let fakeCode = try fakeStation.code(for: fakeGate)

        XCTAssertThrowsError(try scan(gate, at: north(10), code: fakeCode)) { error in
            XCTAssertEqual(error as? CheckpointCodeError, .invalidSignature)
        }
        let report = ScanReport(checkpointCode: fakeCode, scannedAtMillis: clock.millis, location: north(10),
                                nonce: Data(repeating: 3, count: 16), counter: 100,
                                challenge: station.challenge(for: phone))
        XCTAssertEqual(rejection(station.verify(try phone.hackedSign(report), from: phone)), .forgedCheckpoint)
    }

    // MARK: Check 6: zone

    func testScanInsideTheZoneIsAccepted() throws {
        let gate = try addGate(radius: 100)
        let result = try XCTUnwrap(accepted(try scan(gate, at: north(30, accuracy: 10))))
        XCTAssertEqual(result.checkpoint, gate)
        XCTAssertEqual(result.warnings, [])
    }

    /// Exactly on the edge is inside; one meter further is outside, and the log gets the distance.
    func testZoneEdge() throws {
        let gate = try addGate(radius: 100)
        XCTAssertNotNil(accepted(try scan(gate, at: north(100))))
        XCTAssertEqual(rejection(try scan(gate, at: north(101))), .outsideZone(distanceMeters: 101, allowedMeters: 100))
    }

    /// The smallest zone works too: 5 m.
    func testSmallestZone() throws {
        let gate = try addGate(radius: 5)
        XCTAssertNotNil(accepted(try scan(gate, at: north(5))))
        XCTAssertEqual(rejection(try scan(gate, at: north(6))), .outsideZone(distanceMeters: 6, allowedMeters: 5))
    }

    /// GPS accuracy widens the zone: 100 m + 40 m.
    func testAccuracyWidensTheZone() throws {
        let gate = try addGate(radius: 100)
        XCTAssertNotNil(accepted(try scan(gate, at: north(140, accuracy: 40))))
        XCTAssertEqual(rejection(try scan(gate, at: north(141, accuracy: 40))),
                       .outsideZone(distanceMeters: 141, allowedMeters: 140))
    }

    /// The cap: a vague fix adds 50 m at most, however vague it claims to be.
    func testAccuracyCountsForAtMost50Meters() throws {
        let gate = try addGate(radius: 100)
        XCTAssertNotNil(accepted(try scan(gate, at: north(150, accuracy: 50))))
        XCTAssertNotNil(accepted(try scan(gate, at: north(150, accuracy: 80))))
        XCTAssertEqual(rejection(try scan(gate, at: north(151, accuracy: 80))),
                       .outsideZone(distanceMeters: 151, allowedMeters: 150))
        XCTAssertEqual(rejection(try scan(gate, at: north(400, accuracy: 5_000))),
                       .outsideZone(distanceMeters: 400, allowedMeters: 150))
    }

    /// The attack this check is for: a photo of the code, scanned at home, 1.25 km away.
    func testPhotoScannedFarAwayIsRejected() throws {
        let gate = try addGate(radius: 100)
        let reason = try XCTUnwrap(rejection(try scan(gate, at: north(1_250, accuracy: 10))))
        XCTAssertEqual(reason, .outsideZone(distanceMeters: 1_250, allowedMeters: 110))
        XCTAssertTrue(reason.description.contains("1250 m"))
    }

    /// Fail secure: at a checkpoint with a zone, a scan without a GPS position can't show where it was made.
    func testNoGPSAtAZonedCheckpointIsRejected() throws {
        let gate = try addGate()
        XCTAssertEqual(rejection(try scan(gate, at: nil)), .noLocationInZone)
    }

    /// Worse than 100 m: accepted if inside, with a warning. Exactly 100 m: no warning.
    func testLowAccuracyIsAcceptedWithWarning() throws {
        let gate = try addGate(radius: 100)
        XCTAssertEqual(try XCTUnwrap(accepted(try scan(gate, at: north(30, accuracy: 120)))).warnings, [.lowAccuracy])
        XCTAssertEqual(try XCTUnwrap(accepted(try scan(gate, at: north(30, accuracy: 100)))).warnings, [])
    }

    /// Without a zone the position is only recorded: far away is fine, and no position gives the old warning.
    func testCheckpointWithoutZoneKeepsTheOldRules() throws {
        let hall = try station.registry.add(name: "Hall")
        XCTAssertEqual(try XCTUnwrap(accepted(try scan(hall, at: north(900_000, accuracy: 500)))).warnings, [])
        XCTAssertEqual(try XCTUnwrap(accepted(try scan(hall, at: nil))).warnings, [.noLocation])
    }

    // MARK: Order and state

    /// Check 5 runs before check 6: an old code scanned outside the zone is reported as an old code.
    func testOldCodeIsReportedBeforeTheZone() throws {
        let gate = try addGate(radius: 100)
        let oldCode = try station.code(for: gate)
        let renewed = try station.registry.regenerate(id: gate.id)
        XCTAssertEqual(rejection(try scan(renewed, at: north(1_250), code: oldCode)), .outdatedCheckpointCode)
    }

    /// The challenge is used up even when the zone refuses the scan: no second try from closer.
    func testChallengeIsUsedUpWhenTheZoneRefusesTheScan() throws {
        let gate = try addGate(radius: 100)
        let challenge = station.challenge(for: phone)
        XCTAssertEqual(rejection(try scan(gate, at: north(1_250), challenge: challenge)),
                       .outsideZone(distanceMeters: 1_250, allowedMeters: 100))
        XCTAssertEqual(rejection(try scan(gate, at: north(10), challenge: challenge)), .usedChallenge)
    }
}
