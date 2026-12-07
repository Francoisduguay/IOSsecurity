import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The round log's lines and numbers, the evidence check and key fingerprints.
final class StationLogTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private let guardOne = SoftwareSigner()

    func testLogNumbersAreCheckedWhenReadBack() throws {
        var log = StationLog()
        log.append(.stationStarted, at: clock.now)
        log.append(.stationStarted, at: clock.now)
        _ = log.removeEntries(before: clock.now.addingTimeInterval(1))
        log.append(.stationStarted, at: clock.now)
        var decoded = try JSONDecoder().decode(StationLog.self, from: try JSONEncoder().encode(log))
        XCTAssertEqual(decoded, log)
        XCTAssertEqual(decoded.append(.stationStarted, at: clock.now).id, 4, "numbers are never reused")

        let entry = String(decoding: try JSONEncoder().encode(try XCTUnwrap(log.entries.first)), as: UTF8.self)
        XCTAssertTrue(entry.contains("\"id\":3"))
        let zero = entry.replacingOccurrences(of: "\"id\":3", with: "\"id\":0")
        for (entries, nextID) in [("[\(entry)]", 3), ("[\(entry),\(entry)]", 4), ("[]", 0), ("[\(zero)]", 1)] {
            let json = "{\"entries\":\(entries),\"nextID\":\(nextID)}"
            XCTAssertThrowsError(try JSONDecoder().decode(StationLog.self, from: Data(json.utf8)), json)
        }
    }


    func testFingerprint() throws {
        let key = P256.Signing.PrivateKey().publicKey
        let text = KeyFingerprint.text(for: key)
        let hash = Data(SHA256.hash(data: key.x963Representation)).prefix(16).hexEncodedString().uppercased()
        XCTAssertEqual(text.replacingOccurrences(of: " ", with: ""), hash)
        let groups = text.split(separator: " ")
        XCTAssertEqual(groups.count, 8)
        XCTAssertTrue(groups.allSatisfy { $0.count == 4 })
        XCTAssertEqual(KeyFingerprint.short(for: key), String(hash.prefix(4)))
        XCTAssertEqual(KeyFingerprint.text(for: key), text)
        XCTAssertNotEqual(KeyFingerprint.text(for: P256.Signing.PrivateKey().publicKey), text)
    }
    /// Every log line reads as a sentence, and names what it is about.
    func testLogLines() throws {
        let guardRef = GuardRef(name: "Guard One", id: guardOne.publicKey.x963Representation)
        let gate = RoundCheckpoint(try Checkpoint(id: "CP-1", name: "Gate", serial: Checkpoint.newSerial()))
        let lines: [(LogEvent, String)] = [
            (.stationStarted, "Station started."),
            (.guardConnected(guardRef), "Guard One's phone connected."),
            (.roundEnded(number: 2, outcome: .timeUp, missed: [gate]), "Round 2 reached its time limit. Not visited: Gate."),
            (.roundEnded(number: 2, outcome: .completed, missed: []), "Round 2 completed: every checkpoint was visited."),
            (.entriesExpired(count: 3), "3 entries older than 60 days were deleted (retention)."),
            (.checkpointDeleted(gate), "Checkpoint deleted: Gate [CP-1]. Its codes no longer work."),
        ]
        for (event, text) in lines {
            XCTAssertEqual(event.text, text)
        }
        XCTAssertNil(LogEvent.stationStarted.guardRef)
        XCTAssertFalse(LogEvent.stationStarted.isProblem)
    }
    /// The checks of `ScanEvidence` on bytes no station would accept.
    func testEvidenceChecksTheReportAndTheCheckpointCode() throws {
        let station = P256.Signing.PrivateKey()
        let unreadable = Data("not a report".utf8)
        let signedUnreadable = SignedScan(report: unreadable,
                                          signature: try guardOne.signature(for: SignedScan.domain + unreadable))
        XCTAssertThrowsError(try ScanEvidence.check(signedUnreadable, guardKey: guardOne.publicKey,
                                                    stationKey: station.publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .unreadableReport)
        }
        // A report with a checkpoint code signed by another station.
        let otherStation = P256.Signing.PrivateKey()
        let code = try CheckpointCode.make(for: try Checkpoint(id: "CP-1", name: "Gate", serial: Checkpoint.newSerial()),
                                           signingKey: otherStation)
        let report = ScanReport(checkpointCode: code, scannedAtMillis: clock.millis, location: nil,
                                nonce: SecureRandom.bytes(ScanReport.nonceSize), counter: 1,
                                challenge: SecureRandom.bytes(ScanChallenges.size))
        let scan = try guardOne.hackedSign(report)
        XCTAssertThrowsError(try ScanEvidence.check(scan, guardKey: guardOne.publicKey, stationKey: station.publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .badCheckpointCode)
        }
        XCTAssertEqual(try ScanEvidence.check(scan, guardKey: guardOne.publicKey, stationKey: otherStation.publicKey)
            .checkpoint.name, "Gate")
        // Too big: refused before the signature is checked.
        let huge = SignedScan(report: Data(count: SignedScan.maxReportSize + 1), signature: scan.signature)
        XCTAssertThrowsError(try ScanEvidence.check(huge, guardKey: guardOne.publicKey, stationKey: station.publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .badGuardSignature)
        }
    }
}
