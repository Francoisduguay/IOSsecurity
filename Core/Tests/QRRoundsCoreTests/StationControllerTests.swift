import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The station as the Mac app uses it: pairing requests, the round log with its evidence, alerts,
/// rounds, the guards' rights (access, rectification, erasure) and retention.
final class StationControllerTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private let guardOne = SoftwareSigner()
    private let guardTwo = SoftwareSigner()
    private static let noGPS = ScanWarning.noLocation.description

    private func makeApp(key: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
                         backup: StationBackup? = nil) throws -> TestStationApp {
        try TestStationApp(clock: clock, stationKey: key, backup: backup)
    }

    // MARK: Pairing

    /// A pairing request waits in a list, with the code the phone shows, until the supervisor answers.
    func testPairingIsListedUntilTheSupervisorAnswers() throws {
        let app = try makeApp()
        XCTAssertEqual(app.events, [.stationStarted])
        let id = app.connect(try app.pairingLink(guardOne))
        let pending = try XCTUnwrap(app.controller.pendingPairings.first)
        XCTAssertEqual(pending.id, id)
        XCTAssertEqual(pending.guardName, "Guard One")
        XCTAssertEqual(pending.comparisonCode, app.comparisonCode(id))
        XCTAssertEqual(pending.deadline, clock.now.addingTimeInterval(StationLink.approvalTimeout))

        app.approve(id)
        XCTAssertTrue(app.controller.pendingPairings.isEmpty)
        XCTAssertEqual(app.controller.guards.map(\.name), ["Guard One"])
        XCTAssertEqual(app.controller.connectedGuards.map(\.name), ["Guard One"])
        XCTAssertEqual(app.events.last, .guardPaired(GuardRef(guardOne, name: "Guard One")))
        XCTAssertTrue(app.controller.alerts.isEmpty)
    }

    /// Every failed pairing is logged with its reason, and raises an alert, except the supervisor's
    /// own Reject.
    func testFailedPairingsAreLoggedAndAlerted() throws {
        let app = try makeApp()
        func lastAlert() -> StationAlert.Kind? { app.controller.alerts.first?.kind }

        let rejected = app.connect(try app.pairingLink(guardOne))
        app.reject(rejected)
        XCTAssertTrue(app.controller.pendingPairings.isEmpty)
        XCTAssertEqual(app.events.last, .pairingFailed(reason: LinkError.pairingRejected.description))
        XCTAssertNil(lastAlert())

        // The guard sees another comparison code and cancels: the phone leaves before approval.
        let left = app.connect(try app.pairingLink(guardOne))
        XCTAssertEqual(app.controller.pendingPairings.count, 1)
        app.disconnect(left)
        XCTAssertTrue(app.controller.pendingPairings.isEmpty)
        XCTAssertEqual(lastAlert(), .pairingFailed(reason: LinkError.connectionLost.description))

        // Nobody answers for 2 minutes.
        let late = app.connect(try app.pairingLink(guardOne))
        clock.advance(by: StationLink.approvalTimeout + 1)
        app.tick()
        XCTAssertTrue(app.closedByStation.contains(late))
        XCTAssertTrue(app.controller.pendingPairings.isEmpty)
        XCTAssertEqual(lastAlert(), .pairingFailed(reason: LinkError.approvalTimeout.description))

        // A phone that guessed the secret.
        let shown = try PairingCode.parse(app.controller.pairingCode().text, now: clock.now)
        let guessed = PairingCode(stationKey: shown.stationKey, serviceName: shown.serviceName,
                                  secret: SecureRandom.bytes(PairingCode.secretSize), expiresAt: shown.expiresAt)
        app.connect(try PhoneLink(pairingWith: guessed, guardName: "Intruder", signer: guardTwo,
                                  now: { [clock] in clock.now }))
        XCTAssertEqual(lastAlert(), .pairingFailed(reason: LinkError.wrongPairingCode.description))

        // A code from a pairing screen the supervisor closed.
        let link = try app.pairingLink(guardOne)
        app.controller.closePairing()
        app.connect(link)
        XCTAssertEqual(lastAlert(), .pairingFailed(reason: LinkError.pairingClosed.description))

        XCTAssertEqual(app.controller.alerts.count, 4)
        XCTAssertTrue(app.controller.guards.isEmpty)
        XCTAssertEqual(app.events.filter { if case .pairingFailed = $0 { return true }; return false }.count, 5)
    }

    // MARK: Scans and evidence

    /// An accepted scan is logged with the exact signed bytes, which can be checked again later.
    func testAcceptedScanKeepsCheckableEvidence() throws {
        let app = try makeApp()
        let entrance = try app.controller.addCheckpoint(name: "Main entrance")
        let id = try app.pair(guardOne)
        try app.scan(on: id, entrance.id, signer: guardOne, counter: 1)
        XCTAssertEqual(app.lastResult(id)?.accepted, true)

        let record = try XCTUnwrap(app.scanRecords.first)
        XCTAssertEqual(record.guardRef, GuardRef(guardOne, name: "Guard One"))
        XCTAssertEqual(record.checkpointID, entrance.id)
        XCTAssertEqual(record.checkpointName, "Main entrance")
        XCTAssertEqual(record.warnings, [Self.noGPS])
        XCTAssertNil(record.round)
        let entry = try XCTUnwrap(app.controller.log.entries.last)
        let checked = try app.controller.checkEvidence(of: entry)
        XCTAssertEqual(checked.checkpoint, entrance)
        XCTAssertEqual(checked.report.counter, 1)
        XCTAssertEqual(try record.checkEvidence(stationKey: app.stationKey.publicKey), checked)

        // Evidence changed by one bit, put on another guard, on another checkpoint, or checked with
        // another station's key: refused.
        var report = record.evidence.report
        report[report.startIndex + 10] ^= 1
        let changed = ScanRecord(guardRef: record.guardRef, checkpointID: record.checkpointID,
                                 checkpointName: record.checkpointName, warnings: record.warnings, round: nil,
                                 evidence: SignedScan(report: report, signature: record.evidence.signature))
        XCTAssertThrowsError(try changed.checkEvidence(stationKey: app.stationKey.publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .badGuardSignature)
        }
        var otherGuard = record
        otherGuard.guardRef = GuardRef(guardTwo, name: "Guard One")
        XCTAssertThrowsError(try otherGuard.checkEvidence(stationKey: app.stationKey.publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .badGuardSignature)
        }
        let otherCheckpoint = ScanRecord(guardRef: record.guardRef, checkpointID: "CP-2", checkpointName: "Garage",
                                         warnings: [], round: nil, evidence: record.evidence)
        XCTAssertThrowsError(try otherCheckpoint.checkEvidence(stationKey: app.stationKey.publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .doesNotMatchLog)
        }
        XCTAssertThrowsError(try record.checkEvidence(stationKey: P256.Signing.PrivateKey().publicKey)) {
            XCTAssertEqual($0 as? EvidenceError, .badCheckpointCode)
        }
        let started = try XCTUnwrap(app.controller.log.entries.first)
        XCTAssertThrowsError(try app.controller.checkEvidence(of: started)) {
            XCTAssertEqual($0 as? EvidenceError, .noEvidence)
        }
    }

    /// A refused scan is logged with its reason and raises an alert. The notification says nothing
    /// about who or where.
    func testRefusedScanIsLoggedAndAlerted() throws {
        let app = try makeApp()
        let garage = try app.controller.addCheckpoint(name: "Garage")
        let oldCode = try app.controller.checkpointCode(id: garage.id)
        try app.controller.removeCheckpoint(id: garage.id)
        let id = try app.pair(guardOne)
        try app.scan(on: id, code: oldCode, signer: guardOne, counter: 1)

        let reason = ScanRejection.deletedCheckpoint.description
        XCTAssertEqual(app.lastResult(id)?.message, reason)
        XCTAssertEqual(app.events.last, .scanRefused(GuardRef(guardOne, name: "Guard One"), reason: reason))
        XCTAssertEqual(app.events.last?.isProblem, true)
        let alert = try XCTUnwrap(app.controller.alerts.first)
        XCTAssertEqual(alert.kind, .refusedScan(GuardRef(guardOne, name: "Guard One"), reason: reason))
        XCTAssertEqual(alert.message, "Guard One: scan refused. " + reason)

        let notifications = app.controller.takeNotifications()
        XCTAssertEqual(notifications, [alert])
        XCTAssertEqual(alert.title, "Scan refused")
        for text in [alert.title, alert.notificationBody] {
            XCTAssertFalse(text.contains("Guard"))
            XCTAssertFalse(text.contains("Garage"))
        }
        XCTAssertTrue(app.controller.takeNotifications().isEmpty)
    }

    /// At most one notification per category a minute; every alert stays in the app.
    func testNotificationsAreLimitedPerCategory() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let oldCode = try app.controller.checkpointCode(id: gate.id)
        try app.controller.regenerateCheckpoint(id: gate.id)
        let id = try app.pair(guardOne)

        try app.scan(on: id, code: oldCode, signer: guardOne, counter: 1)
        XCTAssertEqual(app.controller.takeNotifications().count, 1)
        clock.advance(by: 30)
        try app.scan(on: id, code: oldCode, signer: guardOne, counter: 2)
        // Another category in the same minute still gets its notification.
        app.disconnect(app.connect(try app.pairingLink(guardTwo, name: "Guard Two")))
        XCTAssertEqual(app.controller.takeNotifications().map(\.category), [.pairing])
        clock.advance(by: 31)
        try app.scan(on: id, code: oldCode, signer: guardOne, counter: 3)
        XCTAssertEqual(app.controller.takeNotifications().map(\.category), [.refusedScan])
        XCTAssertEqual(app.controller.alerts.map(\.category), [.refusedScan, .pairing, .refusedScan, .refusedScan])
        XCTAssertEqual(app.controller.alerts.map(\.id), [4, 3, 2, 1])

        app.controller.dismissAlert(id: 3)
        XCTAssertEqual(app.controller.alerts.map(\.id), [4, 2, 1])
        app.controller.dismissAllAlerts()
        XCTAssertTrue(app.controller.alerts.isEmpty)
    }

    /// The app keeps the latest 100 alerts; the log keeps everything.
    func testAlertsAreCapped() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let oldCode = try app.controller.checkpointCode(id: gate.id)
        try app.controller.regenerateCheckpoint(id: gate.id)
        let id = try app.pair(guardOne)
        for counter in 1...UInt64(StationController.maxAlerts + 5) {
            try app.scan(on: id, code: oldCode, signer: guardOne, counter: counter)
        }
        XCTAssertEqual(app.controller.alerts.count, StationController.maxAlerts)
        XCTAssertEqual(app.controller.alerts.first?.id, StationController.maxAlerts + 5)
        XCTAssertEqual(app.events.filter { if case .scanRefused = $0 { return true }; return false }.count,
                       StationController.maxAlerts + 5)
    }

    // MARK: Rounds

    /// A round ends as soon as every one of its checkpoints has an accepted scan.
    func testRoundCompletesWhenEveryCheckpointIsVisited() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let garage = try app.controller.addCheckpoint(name: "Garage")
        let roof = try app.controller.addCheckpoint(name: "Roof")
        let id = try app.pair(guardOne)
        try app.controller.startRound(checkpointIDs: [gate.id, garage.id], duration: 600)
        let round = try XCTUnwrap(app.controller.round)
        XCTAssertEqual(round.number, 1)
        XCTAssertEqual(round.deadline, clock.now.addingTimeInterval(600))
        XCTAssertEqual(app.events.last, .roundStarted(number: 1, checkpoints: [RoundCheckpoint(gate), RoundCheckpoint(garage)],
                                                      deadline: round.deadline))

        try app.scan(on: id, roof.id, signer: guardOne, counter: 1)
        XCTAssertNil(app.scanRecords.last?.round)
        clock.advance(by: 60)
        try app.scan(on: id, gate.id, signer: guardOne, counter: 2)
        XCTAssertEqual(app.scanRecords.last?.round, 1)
        let firstVisit = clock.now
        clock.advance(by: 60)
        try app.scan(on: id, gate.id, signer: guardOne, counter: 3)
        XCTAssertEqual(app.scanRecords.last?.round, 1)
        XCTAssertEqual(app.controller.round?.visits,
                       [RoundVisit(checkpointID: gate.id, time: firstVisit, guardID: guardOne.publicKey.x963Representation)])
        XCTAssertEqual(app.controller.round?.missed, [RoundCheckpoint(garage)])
        XCTAssertEqual(app.controller.round?.isRunning, true)

        try app.scan(on: id, garage.id, signer: guardOne, counter: 4)
        XCTAssertEqual(app.controller.round?.outcome, .completed)
        XCTAssertEqual(app.controller.round?.endedAt, clock.now)
        XCTAssertEqual(app.events.last, .roundEnded(number: 1, outcome: .completed, missed: []))
        XCTAssertTrue(app.controller.alerts.isEmpty)

        try app.controller.startRound(checkpointIDs: [roof.id], duration: 60)
        XCTAssertEqual(app.controller.round?.number, 2)
    }

    /// At the time limit, the checkpoints not visited are reported. A scan after the limit doesn't count.
    func testRoundTimeLimitReportsMissedCheckpoints() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let garage = try app.controller.addCheckpoint(name: "Garage")
        let id = try app.pair(guardOne)
        try app.controller.startRound(checkpointIDs: [gate.id, garage.id], duration: 60)
        try app.scan(on: id, gate.id, signer: guardOne, counter: 1)
        clock.advance(by: 60)
        app.tick()
        XCTAssertEqual(app.controller.round?.isRunning, true, "exactly at the limit, the round still runs")
        clock.advance(by: 1)
        try app.scan(on: id, garage.id, signer: guardOne, counter: 2)
        XCTAssertEqual(app.lastResult(id)?.accepted, true)
        XCTAssertNil(app.scanRecords.last?.round)
        app.tick()

        XCTAssertEqual(app.controller.round?.outcome, .timeUp)
        XCTAssertEqual(app.controller.round?.missed, [RoundCheckpoint(garage)])
        XCTAssertEqual(app.events.last, .roundEnded(number: 1, outcome: .timeUp, missed: [RoundCheckpoint(garage)]))
        XCTAssertEqual(app.events.last?.isProblem, true)
        let alert = try XCTUnwrap(app.controller.alerts.first)
        XCTAssertEqual(alert.kind, .missedCheckpoints(round: 1, checkpoints: [RoundCheckpoint(garage)]))
        XCTAssertEqual(alert.message, "Round 1 reached its time limit. Not visited: Garage [CP-2].")
        XCTAssertEqual(app.controller.takeNotifications().map(\.title), ["Round not completed in time"])
        app.tick()
        XCTAssertEqual(app.controller.alerts.count, 1)
    }

    func testRoundRules() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        for duration in [59, 86_401, .nan, .infinity, -60] as [TimeInterval] {
            XCTAssertThrowsError(try app.controller.startRound(checkpointIDs: [gate.id], duration: duration)) {
                XCTAssertEqual($0 as? RoundError, .invalidDuration)
            }
        }
        XCTAssertThrowsError(try app.controller.startRound(checkpointIDs: [], duration: 600)) {
            XCTAssertEqual($0 as? RoundError, .noCheckpoints)
        }
        XCTAssertThrowsError(try app.controller.startRound(checkpointIDs: [gate.id, gate.id], duration: 600)) {
            XCTAssertEqual($0 as? RoundError, .duplicateCheckpoint)
        }
        XCTAssertThrowsError(try app.controller.startRound(checkpointIDs: ["CP-9"], duration: 600)) {
            XCTAssertEqual($0 as? RoundError, .unknownCheckpoint)
        }
        XCTAssertNil(app.controller.round)

        try app.controller.startRound(checkpointIDs: [gate.id], duration: 60)
        XCTAssertThrowsError(try app.controller.startRound(checkpointIDs: [gate.id], duration: 600)) {
            XCTAssertEqual($0 as? RoundError, .roundInProgress)
        }
        app.controller.stopRound()
        XCTAssertEqual(app.controller.round?.outcome, .stopped)
        XCTAssertEqual(app.events.last, .roundEnded(number: 1, outcome: .stopped, missed: [RoundCheckpoint(gate)]))
        XCTAssertTrue(app.controller.alerts.isEmpty, "the supervisor stopped it")
        app.controller.stopRound()
        XCTAssertEqual(app.events.filter { if case .roundEnded = $0 { return true }; return false }.count, 1)
        // A scan after the round was stopped, before its time limit, doesn't count for it.
        let id = try app.pair(guardOne)
        try app.scan(on: id, gate.id, signer: guardOne, counter: 1)
        XCTAssertNil(app.scanRecords.last?.round)
        XCTAssertEqual(app.controller.round?.visits, [])
        try app.controller.startRound(checkpointIDs: [gate.id], duration: 86_400)
    }

    /// A phone that disconnects during a round raises an alert; not when it reconnects at once (its
    /// newer connection replaces the old one) or when the supervisor revoked it.
    func testDisconnectionDuringARoundIsAlerted() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let first = try app.pair(guardOne)
        app.disconnect(first)
        XCTAssertEqual(app.events.last, .guardDisconnected(GuardRef(guardOne, name: "Guard One"),
                                                           reason: LinkError.connectionLost.description))
        XCTAssertEqual(app.events.last?.isProblem, false)
        XCTAssertTrue(app.controller.alerts.isEmpty, "no round")

        let second = app.connect(try app.reconnectLink(guardOne))
        XCTAssertEqual(app.events.last, .guardConnected(GuardRef(guardOne, name: "Guard One")))
        try app.controller.startRound(checkpointIDs: [gate.id], duration: 600)
        let third = app.connect(try app.reconnectLink(guardOne))
        XCTAssertTrue(app.closedByStation.contains(second))
        XCTAssertTrue(app.controller.alerts.isEmpty, "replaced by a newer connection")

        app.disconnect(third)
        XCTAssertEqual(app.controller.alerts.first?.kind,
                       .guardDisconnectedDuringRound(GuardRef(guardOne, name: "Guard One"),
                                                     reason: LinkError.connectionLost.description))
        XCTAssertEqual(app.controller.takeNotifications().map(\.title), ["Phone disconnected during a round"])

        app.connect(try app.reconnectLink(guardOne))
        app.apply(try app.controller.revokeGuard(id: guardOne.publicKey.x963Representation))
        XCTAssertEqual(app.controller.alerts.count, 1, "revoked by the supervisor")
        XCTAssertEqual(Array(app.events.suffix(2)), [
            .guardRevoked(GuardRef(guardOne, name: "Guard One")),
            .guardDisconnected(GuardRef(guardOne, name: "Guard One"), reason: LinkError.guardRevoked.description),
        ])
        XCTAssertTrue(app.controller.guards.isEmpty)
        XCTAssertThrowsError(try app.controller.revokeGuard(id: guardOne.publicKey.x963Representation)) {
            XCTAssertEqual($0 as? PairedGuardsError, .unknownGuard)
        }
    }

    // MARK: Denial of service

    /// Someone flooding the station with bad connections can't fill the log: 5 lines a minute, then
    /// a count.
    func testRefusedConnectionsAreCountedNotFlooded() throws {
        let app = try makeApp()
        let oversized = Data([0xFF, 0xFF, 0xFF, 0xFF])
        for _ in 0..<12 {
            let id = app.openRaw()
            app.inject(oversized, on: id)
            XCTAssertTrue(app.closedByStation.contains(id))
        }
        XCTAssertEqual(app.controller.refusedConnections, 12)
        let refused = LogEvent.connectionRefused(reason: LinkError.frameTooLarge.description)
        XCTAssertEqual(app.events.filter { $0 == refused }.count, StationController.refusalsLoggedPerMinute)
        clock.advance(by: 59)
        app.tick()
        XCTAssertFalse(app.events.contains(.connectionsNotLogged(count: 7)))
        clock.advance(by: 1)
        app.tick()
        XCTAssertEqual(app.events.last, .connectionsNotLogged(count: 7))
        XCTAssertEqual(app.events.last?.isProblem, true)
        // A new minute: the next refusal is logged again.
        app.inject(oversized, on: app.openRaw())
        XCTAssertEqual(app.events.last, refused)
        XCTAssertTrue(app.controller.alerts.isEmpty)
        XCTAssertEqual(app.controller.openConnections, 0)
    }

    func testTooManyConnectionsAreRefused() throws {
        let app = try makeApp()
        for _ in 0..<StationLink.maxConnections {
            _ = app.openRaw()
        }
        XCTAssertTrue(app.closedByStation.isEmpty)
        let extra = app.openRaw()
        XCTAssertEqual(app.closedByStation, [extra])
        XCTAssertEqual(app.events.last, .connectionRefused(reason: LinkError.tooManyConnections.description))
    }

    // MARK: Guards' rights and retention

    /// Right of access (export), rectification (rename) and erasure (delete), per docs/privacy-gdpr.md.
    func testGuardsCanGetCorrectAndEraseTheirData() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let garage = try app.controller.addCheckpoint(name: "Garage")
        let one = try app.pair(guardOne)
        let two = try app.pair(guardTwo, name: "Guard Two")
        try app.controller.startRound(checkpointIDs: [gate.id, garage.id], duration: 600)
        try app.scan(on: one, gate.id, signer: guardOne, counter: 1)
        try app.scan(on: two, gate.id, signer: guardTwo, counter: 1)
        app.disconnect(two)
        let oneID = guardOne.publicKey.x963Representation
        let twoID = guardTwo.publicKey.x963Representation

        // Access: the guard's own entries, with the keys to check the evidence.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let export = try decoder.decode(GuardExport.self, from: try app.controller.exportEntries(ofGuard: oneID))
        XCTAssertEqual(export.guardKey, oneID)
        XCTAssertEqual(export.stationKey, app.stationKey.publicKey.x963Representation)
        XCTAssertEqual(export.entries.map(\.event), app.controller.entries(ofGuard: oneID).map(\.event))
        XCTAssertEqual(export.entries.count, 2)
        XCTAssertTrue(export.entries.allSatisfy { $0.event.guardRef?.id == oneID })
        guard case let .scanAccepted(exported)? = export.entries.last?.event else {
            return XCTFail("the export has the guard's scan")
        }
        let stationKey = try P256.Signing.PublicKey(x963Representation: export.stationKey)
        XCTAssertEqual(try exported.checkEvidence(stationKey: stationKey).checkpoint.id, gate.id)

        // Rectification: every line, and the open connection.
        try app.controller.renameGuard(id: oneID, to: "Guard 1")
        XCTAssertEqual(Set(app.controller.entries(ofGuard: oneID).compactMap { $0.event.guardRef?.name }), ["Guard 1"])
        XCTAssertEqual(app.events.last, .guardRenamed(GuardRef(guardOne, name: "Guard 1")))
        XCTAssertEqual(app.controller.guards.map(\.name), ["Guard 1", "Guard Two"])
        try app.scan(on: one, gate.id, signer: guardOne, counter: 2)
        XCTAssertEqual(app.scanRecords.last?.guardRef.name, "Guard 1")
        XCTAssertThrowsError(try app.controller.renameGuard(id: oneID, to: " ")) {
            XCTAssertEqual($0 as? PairedGuardsError, .invalidName)
        }
        XCTAssertThrowsError(try app.controller.renameGuard(id: Data(count: 65), to: "Nobody")) {
            XCTAssertEqual($0 as? PairedGuardsError, .unknownGuard)
        }
        XCTAssertEqual(app.controller.alerts.first?.kind,
                       .guardDisconnectedDuringRound(GuardRef(guardTwo, name: "Guard Two"),
                                                     reason: LinkError.connectionLost.description))

        // Erasure: the guard's lines go, with their name in the alerts and the round.
        let twoEntries = app.controller.entries(ofGuard: twoID).count
        XCTAssertEqual(twoEntries, 3)
        XCTAssertEqual(app.controller.deleteEntries(ofGuard: twoID), twoEntries)
        XCTAssertTrue(app.controller.entries(ofGuard: twoID).isEmpty)
        XCTAssertEqual(app.controller.entries(ofGuard: oneID).count, 4)
        XCTAssertEqual(app.events.last, .guardEntriesDeleted(count: twoEntries))
        XCTAssertTrue(app.controller.alerts.isEmpty)
        XCTAssertEqual(app.controller.round?.visits.map(\.guardID), [oneID])
    }

    /// An accepted scan is saved before the phone hears "accepted" (the app saves first when
    /// `hasUnsavedScans` is true). Other changes wait for the next second's save.
    func testAcceptedScansAreSavedBeforeTheAnswer() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let id = try app.pair(guardOne)
        XCTAssertTrue(app.controller.hasUnsavedChanges)
        XCTAssertFalse(app.controller.hasUnsavedScans)
        app.controller.markSaved()

        try app.scan(on: id, gate.id, signer: guardOne, counter: 1)
        XCTAssertEqual(app.scanRecords.count, 1)
        XCTAssertTrue(app.controller.hasUnsavedScans)
        XCTAssertTrue(app.controller.hasUnsavedChanges)
        app.controller.markSaved()
        XCTAssertFalse(app.controller.hasUnsavedScans)
        XCTAssertFalse(app.controller.hasUnsavedChanges)

        // A refused scan (the same counter again) is logged, but needs no save before the answer.
        try app.scan(on: id, gate.id, signer: guardOne, counter: 1)
        XCTAssertEqual(app.scanRecords.count, 1)
        XCTAssertTrue(app.controller.hasUnsavedChanges)
        XCTAssertFalse(app.controller.hasUnsavedScans)
    }

    /// When the save fails, the answers become closes: no "accepted" for a scan that isn't on disk.
    func testAnswersAreWithheldWhenTheScanCantBeSaved() {
        let commands: [NetworkCommand] = [.send(Data([1]), to: 4), .send(Data([2]), to: 4), .close(7),
                                          .send(Data([3]), to: 7), .send(Data([4]), to: 9)]
        XCTAssertEqual(NetworkCommand.withoutAnswers(commands), [.close(4), .close(7), .close(9)])
        XCTAssertEqual(NetworkCommand.withoutAnswers([]), [])
    }

    /// A revoked phone's guard keeps their rights: still named from the log, until their entries are
    /// deleted.
    func testRevokedGuardsAreStillNamedFromTheLog() throws {
        let app = try makeApp()
        let oneID = guardOne.publicKey.x963Representation
        let twoID = guardTwo.publicKey.x963Representation
        _ = try app.pair(guardOne)
        _ = try app.pair(guardTwo, name: "Guard Two")
        app.connect(try app.reconnectLink(guardOne))
        XCTAssertEqual(app.controller.log.entries.compactMap(\.event.guardRef?.id).filter { $0 == oneID }.count, 3)
        XCTAssertEqual(app.controller.log.guardRefs.map(\.id), [oneID, twoID])

        _ = try app.controller.revokeGuard(id: twoID)
        XCTAssertEqual(app.controller.guards.map(\.id), [oneID])
        XCTAssertEqual(app.controller.log.guardRefs.map(\.name), ["Guard One", "Guard Two"])
        XCTAssertEqual(app.controller.guardName(id: twoID), "Guard Two")
        try app.controller.renameGuard(id: oneID, to: "Guard 1")
        XCTAssertEqual(app.controller.guardName(id: oneID), "Guard 1")
        XCTAssertEqual(app.controller.log.guardRefs.map(\.name), ["Guard 1", "Guard Two"])

        app.controller.deleteEntries(ofGuard: twoID)
        XCTAssertEqual(app.controller.log.guardRefs.map(\.id), [oneID])
        XCTAssertNil(app.controller.guardName(id: twoID))
        XCTAssertNil(app.controller.guardName(id: Data(count: 65)))
    }

    /// The round's visits forget an erased guard, and keep the visit.
    func testErasingAGuardKeepsTheVisitWithoutTheGuard() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let id = try app.pair(guardOne)
        try app.controller.startRound(checkpointIDs: [gate.id], duration: 600)
        try app.scan(on: id, gate.id, signer: guardOne, counter: 1)
        app.controller.deleteEntries(ofGuard: guardOne.publicKey.x963Representation)
        XCTAssertEqual(app.controller.round?.visits.count, 1)
        XCTAssertNil(app.controller.round?.visits.first?.guardID)
        XCTAssertEqual(app.controller.round?.outcome, .completed)
    }

    /// Entries older than 60 days are deleted when the station starts and every day after.
    func testRetentionDeletesOldEntries() throws {
        let day: TimeInterval = 86_400
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        try app.controller.startRound(checkpointIDs: [gate.id], duration: 60)
        app.controller.stopRound()
        clock.advance(by: 59 * day)
        try app.controller.addCheckpoint(name: "Garage")
        let kept = app.controller.log.entries.count - 4
        app.tick()
        XCTAssertEqual(app.events.count, 5, "nothing is 60 days old yet")

        clock.advance(by: 1 * day + 1)
        app.tick()
        // Started, Gate added, round started and stopped: 4 entries older than 60 days.
        XCTAssertEqual(app.events.first, .checkpointAdded(RoundCheckpoint(try XCTUnwrap(app.controller.checkpoints.last))))
        XCTAssertEqual(app.controller.log.entries.count, kept + 1)
        XCTAssertEqual(app.events.last, .entriesExpired(count: 4))
        XCTAssertNil(app.controller.round, "the round ended more than 60 days ago")
        XCTAssertEqual(app.controller.log.entries.map(\.id), [5, 6])

        // At launch: a backup whose entries are all too old.
        let backup = app.controller.backup
        clock.advance(by: 61 * day)
        let restarted = try makeApp(key: app.stationKey, backup: backup)
        XCTAssertEqual(restarted.events, [.stationStarted, .entriesExpired(count: 2)])
        XCTAssertEqual(restarted.controller.log.entries.map(\.id), [7, 8])
    }

    // MARK: Restart

    /// After a restart from the backup, the station has everything back: checkpoints, guards, log,
    /// round, and each phone's counter. (The encrypted file itself: `StationBackupTests`.)
    func testRestartFromTheBackup() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate")
        let garage = try app.controller.addCheckpoint(name: "Garage")
        let id = try app.pair(guardOne)
        try app.controller.startRound(checkpointIDs: [gate.id, garage.id], duration: 600)
        for counter in 1...3 as ClosedRange<UInt64> {
            try app.scan(on: id, gate.id, signer: guardOne, counter: counter)
        }
        XCTAssertTrue(app.controller.hasUnsavedChanges)
        let saved = try JSONEncoder().encode(app.controller.backup)
        app.controller.markSaved()
        XCTAssertFalse(app.controller.hasUnsavedChanges)
        let backup = try JSONDecoder().decode(StationBackup.self, from: saved)
        XCTAssertEqual(backup, app.controller.backup)
        XCTAssertEqual(backup.lastCounters, [guardOne.publicKey.x963Representation: 3])

        clock.advance(by: 30)
        let restarted = try makeApp(key: app.stationKey, backup: backup)
        XCTAssertEqual(restarted.controller.checkpoints, app.controller.checkpoints)
        XCTAssertEqual(restarted.controller.guards, app.controller.guards)
        XCTAssertEqual(restarted.controller.round, app.controller.round)
        XCTAssertEqual(Array(restarted.controller.log.entries.dropLast()), app.controller.log.entries)
        XCTAssertEqual(restarted.events.last, .stationStarted)
        XCTAssertTrue(restarted.controller.hasUnsavedChanges)

        // The phone reconnects without pairing; its counter goes on with no false gap warning.
        let again = restarted.connect(try restarted.reconnectLink(guardOne))
        try restarted.scan(on: again, garage.id, signer: guardOne, counter: 4)
        XCTAssertEqual(restarted.scanRecords.last?.warnings, [Self.noGPS])
        XCTAssertEqual(restarted.controller.round?.outcome, .completed)
        // An old counter number is still refused after the restart.
        try restarted.scan(on: again, gate.id, signer: guardOne, counter: 2)
        XCTAssertEqual(restarted.lastResult(again)?.message, ScanRejection.counterRollback.description)
        // A new checkpoint gets a new ID, never an old one.
        XCTAssertEqual(try restarted.controller.addCheckpoint(name: "Roof").id, "CP-3")
    }

    /// The Bonjour name comes from the key, and is a valid name.
    func testServiceNameAndFingerprint() throws {
        let key = P256.Signing.PrivateKey()
        let name = StationController.serviceName(for: key.publicKey)
        XCTAssertEqual(name, "QR Rounds " + KeyFingerprint.short(for: key.publicKey))
        XCTAssertNoThrow(try PairingCode.validateServiceName(name))
        let controller = try StationController(stationKey: key, serviceName: name, now: { [clock] in clock.now })
        XCTAssertEqual(controller.serviceName, name)
        XCTAssertEqual(controller.fingerprint, KeyFingerprint.text(for: key.publicKey))
        XCTAssertEqual(controller.stationPublicKey.x963Representation, key.publicKey.x963Representation)
        XCTAssertThrowsError(try StationController(stationKey: key, serviceName: "", now: { [clock] in clock.now }))
    }

    /// Checkpoint changes are logged, and an unknown checkpoint is refused.
    func testCheckpointChangesAreLogged() throws {
        let app = try makeApp()
        let gate = try app.controller.addCheckpoint(name: "Gate", zone: try TestSite.zone(radius: 30))
        let renewed = try app.controller.regenerateCheckpoint(id: gate.id)
        XCTAssertNotEqual(renewed.serial, gate.serial)
        let code = try app.controller.checkpointCode(id: gate.id)
        XCTAssertEqual(try CheckpointCode.verify(code, stationKey: app.stationKey.publicKey), renewed)
        try app.controller.removeCheckpoint(id: gate.id)
        XCTAssertEqual(Array(app.events.dropFirst()), [
            .checkpointAdded(RoundCheckpoint(gate)),
            .checkpointRegenerated(RoundCheckpoint(gate)),
            .checkpointDeleted(RoundCheckpoint(gate)),
        ])
        XCTAssertThrowsError(try app.controller.removeCheckpoint(id: gate.id)) {
            XCTAssertEqual($0 as? CheckpointRegistryError, .unknownCheckpoint)
        }
        XCTAssertThrowsError(try app.controller.regenerateCheckpoint(id: gate.id))
        XCTAssertThrowsError(try app.controller.checkpointCode(id: gate.id))
        XCTAssertThrowsError(try app.controller.addCheckpoint(name: ""))
        XCTAssertEqual(app.events.count, 4)
    }
}
