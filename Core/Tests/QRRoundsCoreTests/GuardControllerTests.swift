import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The guard's phone (`GuardController`) against a real station (`StationController`), in memory.
final class GuardControllerTests: XCTestCase {
    private func acceptedScans(_ world: GuardWorld) -> Int {
        world.station.log.entries.filter { entry in
            if case .scanAccepted = entry.event {
                return true
            }
            return false
        }.count
    }

    private let noGPS = "The phone had no GPS position for this scan."

    // MARK: Pairing and scanning

    /// Pairing, then two scans. The pairing is saved only after the supervisor approves, and each
    /// counter is saved before the scan that uses it leaves the phone.
    func testPairThenScan() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        XCTAssertEqual(world.phone.status, .notPaired)

        world.run(try world.phone.startPairing(code: world.pairingCodeText(), guardName: "Guard One"))
        world.deliver()
        let pending = try XCTUnwrap(world.station.pendingPairings.first)
        XCTAssertEqual(world.phone.status, .waitingForApproval(comparisonCode: pending.comparisonCode))
        XCTAssertEqual(pending.guardName, "Guard One")
        XCTAssertNil(world.store.pairing, "nothing is saved before the supervisor approves")

        world.approve()
        let expected = try GuardPairing(stationKey: world.stationKey.publicKey, serviceName: "QR Rounds station",
                                        guardName: "Guard One")
        XCTAssertEqual(world.phone.status, .ready)
        XCTAssertEqual(world.phone.pairing, expected)
        XCTAssertEqual(world.store.pairing, expected)
        XCTAssertEqual(world.store.counter, 0)
        XCTAssertNil(world.phone.problem)
        XCTAssertEqual(world.phone.guardKey.x963Representation, world.signer.publicKey.x963Representation)

        let code = try world.checkpointCode(gate.id)
        for counter: UInt64 in [1, 2] {
            world.phoneDoes { $0.scan(code: code) }
            XCTAssertEqual(world.phone.status, .scanning(checkpoint: "Gate"))
            XCTAssertEqual(world.phone.pendingCheckpoint, gate)
            XCTAssertEqual(world.positionRequests, Int(counter))
            var acceptedWhenSaved: Int?
            world.store.onSave = { [unowned world] _ in
                acceptedWhenSaved = self.acceptedScans(world)
            }
            world.phoneDoes { $0.positionRead(nil) }
            world.store.onSave = nil
            XCTAssertEqual(acceptedWhenSaved, Int(counter) - 1, "the counter is saved before the scan leaves")
            XCTAssertEqual(world.store.counter, counter)
            XCTAssertEqual(world.phone.counter, counter)
            XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
            XCTAssertEqual(world.phone.status, .ready)
            XCTAssertNil(world.phone.pendingCheckpoint)
        }
        XCTAssertEqual(acceptedScans(world), 2)
    }

    /// A fake, foreign or damaged code is refused on the phone: no GPS reading, no Face ID, nothing
    /// sent, the counter unchanged.
    func testFakeCodesAreRefusedBeforeGPSAndFaceID() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        try world.pair()
        let signatures = world.signer.signatures
        let real = try world.checkpointCode(gate.id)
        let fake = try CheckpointCode.make(for: try Checkpoint(id: gate.id, name: "Gate", serial: gate.serial),
                                           signingKey: P256.Signing.PrivateKey())
        var edited = Array(real)
        edited[10] = edited[10] == "A" ? "B" : "A"
        let cases: [(String, String)] = [
            (fake, "This checkpoint code is not signed by your station: it may be a fake. Nothing was sent."),
            (String(edited), "This checkpoint code is not signed by your station: it may be a fake. Nothing was sent."),
            ("https://example.com", "This QR code is not a QR Rounds checkpoint. Nothing was sent."),
            (world.pairingCodeText(), "This QR code is not a QR Rounds checkpoint. Nothing was sent."),
            (real + String(repeating: "A", count: 2_000), "This QR code is not a QR Rounds checkpoint. Nothing was sent."),
        ]
        for (code, reason) in cases {
            world.phoneDoes { $0.scan(code: code) }
            XCTAssertEqual(world.phone.lastOutcome, .notSent(reason))
            XCTAssertEqual(world.phone.status, .ready)
        }
        XCTAssertEqual(world.positionRequests, 0, "no GPS reading")
        XCTAssertEqual(world.signer.signatures, signatures, "no Face ID")
        XCTAssertEqual(world.phone.counter, 0)
        XCTAssertNil(world.lastStationScan, "nothing reached the station")

        // The real code still works afterwards.
        world.phoneDoes { $0.scan(code: real) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
    }

    /// A code signed by the station but no longer valid passes the phone's check; the station
    /// refuses it and the phone shows the reason. The next challenge came with the answer.
    func testStationRefusalIsShown() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        let oldCode = try world.checkpointCode(gate.id)
        _ = try world.station.regenerateCheckpoint(id: gate.id)
        let newCode = try world.checkpointCode(gate.id)
        try world.pair()

        world.phoneDoes { $0.scan(code: oldCode) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .refused(ScanRejection.outdatedCheckpointCode.description))
        XCTAssertEqual(world.phone.status, .ready)

        world.phoneDoes { $0.scan(code: newCode) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
    }

    /// At a checkpoint with a zone, no position means nothing is sent (no Face ID either). With a
    /// position inside the zone the scan is accepted; far away, the station refuses it.
    func testZonedCheckpointNeedsAPosition() throws {
        let world = try GuardWorld()
        let garage = try world.station.addCheckpoint(
            name: "Garage", zone: try CheckpointZone(latitude: 45, longitude: 5, radiusMeters: 30))
        try world.pair()
        let code = try world.checkpointCode(garage.id)
        let signatures = world.signer.signatures

        world.phoneDoes { $0.scan(code: code) }
        XCTAssertNotNil(world.phone.pendingCheckpoint?.zone, "the app can tell the guard a position is needed")
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .notSent(
            "Garage checks your position, and the phone has none (location off, refused or unavailable). "
                + "Nothing was sent."))
        XCTAssertEqual(world.signer.signatures, signatures)
        XCTAssertEqual(world.phone.counter, 0)
        XCTAssertEqual(world.phone.status, .ready)
        XCTAssertNil(world.lastStationScan)

        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(GeoFix(latitude: 45, longitude: 5, accuracyMeters: 8)) }
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Garage."))

        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(GeoFix(latitude: 45.01, longitude: 5, accuracyMeters: 8)) }
        guard case let .refused(reason)? = world.phone.lastOutcome else {
            return XCTFail("refused by the station")
        }
        // About 1112 m away; the zone allows 30 m + the 8 m accuracy.
        XCTAssertTrue(reason.hasPrefix("Refused: the phone was 111"), reason)
        XCTAssertTrue(reason.hasSuffix("its zone allows 38 m."), reason)
    }

    /// Face ID cancelled: nothing is sent, the counter doesn't move, and the same challenge works next.
    func testCancelledFaceIDSendsNothing() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        try world.pair()
        let code = try world.checkpointCode(gate.id)

        world.signer.cancels = true
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .notSent(LinkError.guardSigningFailed.description))
        XCTAssertEqual(world.phone.counter, 0)
        XCTAssertEqual(world.store.counter, 0)
        XCTAssertNil(world.lastStationScan)
        XCTAssertEqual(world.phone.status, .ready)

        world.signer.cancels = false
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        // No "earlier scans never arrived" warning: no counter was skipped.
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
        XCTAssertEqual(world.phone.counter, 1)
    }

    /// If the counter can't be saved, the scan doesn't leave: a counter is never used twice.
    func testUnsavedCounterSendsNothing() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        try world.pair()
        let code = try world.checkpointCode(gate.id)

        world.store.failCounter = true
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .notSent("The phone couldn't save its scan counter, so nothing was sent."))
        XCTAssertEqual(world.phone.counter, 0)
        XCTAssertNil(world.lastStationScan)

        world.store.failCounter = false
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
    }

    /// One scan at a time: a second scan while the first one waits for its answer is refused.
    func testOneScanAtATime() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        let code = try world.checkpointCode(gate.id)

        world.phoneDoes { $0.scan(code: code) }
        XCTAssertEqual(world.phone.lastOutcome, .notSent(
            "Not ready: wait until the station is connected, then scan again. Nothing was sent."))
        XCTAssertEqual(world.positionRequests, 0)

        try world.pair()
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.scan(code: code) }
        XCTAssertEqual(world.positionRequests, 1, "the second scan is refused while the first one is on its way")
        XCTAssertEqual(world.phone.status, .scanning(checkpoint: "Gate"))

        world.run(world.phone.positionRead(nil))
        world.run(world.phone.scan(code: code))
        XCTAssertEqual(world.phone.lastOutcome, .notSent(
            "Not ready: wait until the station is connected, then scan again. Nothing was sent."))
        world.run(world.phone.positionRead(nil))
        world.deliver()
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
        XCTAssertEqual(acceptedScans(world), 1)
        XCTAssertEqual(world.phone.counter, 1)
    }

    // MARK: Connections

    /// A lost connection: a new connection after 2 s, with a new handshake (Face ID again). While the
    /// station can't be found: 2, 4, 8, 16, then every 30 s, and 2 s again after a success.
    func testReconnectsWithANewHandshake() throws {
        let world = try GuardWorld()
        try world.pair()
        let signatures = world.signer.signatures
        let start = world.clock.now

        world.cut()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: start.addingTimeInterval(2)))
        XCTAssertEqual(world.phone.problem, LinkError.connectionLost.description)
        world.clock.advance(by: 1)
        world.tick()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: start.addingTimeInterval(2)))
        world.clock.advance(by: 1)
        world.tick()
        XCTAssertEqual(world.phone.status, .ready)
        XCTAssertNil(world.phone.problem)
        XCTAssertEqual(world.signer.signatures, signatures + 1, "a new handshake, so Face ID again")

        world.stationReachable = false
        world.cut()
        var delays: [TimeInterval] = []
        for _ in 0..<6 {
            guard case let .disconnected(retryAt?) = world.phone.status else {
                return XCTFail("waits, then tries again")
            }
            delays.append(retryAt.timeIntervalSince(world.clock.now))
            world.clock.now = retryAt
            world.tick()
        }
        XCTAssertEqual(delays, [2, 4, 8, 16, 30, 30])
        XCTAssertTrue(world.phone.problem?.hasPrefix("The station was not found") == true)

        world.stationReachable = true
        guard case let .disconnected(retryAt?) = world.phone.status else {
            return XCTFail("waits")
        }
        world.clock.now = retryAt
        world.tick()
        XCTAssertEqual(world.phone.status, .ready)
        world.cut()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: world.clock.now.addingTimeInterval(2)))
    }

    /// The connection is lost during the handshake, before the phone's identity: an ordinary loss,
    /// tried again later (not a refusal by the station).
    func testConnectionLostDuringTheHandshakeIsTriedAgain() throws {
        let world = try GuardWorld()
        try world.pair()
        world.cut()
        world.clock.advance(by: 2)
        world.run(world.phone.tick())
        XCTAssertEqual(world.phone.status, .connecting, "the hello waits on the network")
        world.cut()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: world.clock.now.addingTimeInterval(4)))
    }

    /// Face ID cancelled during a connection's handshake: no new try (and no new Face ID prompt)
    /// until the guard taps Connect.
    func testCancelledFaceIDWhileConnectingWaitsForTheGuard() throws {
        let world = try GuardWorld()
        try world.pair()
        world.cut()
        world.signer.cancels = true
        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: nil))
        XCTAssertEqual(world.phone.problem, LinkError.guardSigningFailed.description)

        world.clock.advance(by: 600)
        world.tick()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: nil))

        world.signer.cancels = false
        world.phoneDoes { $0.connect() }
        XCTAssertEqual(world.phone.status, .ready)
    }

    /// The supervisor revokes the phone. It tries once more (a new handshake, so one Face ID), the
    /// station closes that connection after the phone's identity, and the phone stops trying:
    /// otherwise it would ask for Face ID every 30 seconds.
    func testRevokedPhoneStopsAskingForFaceID() throws {
        let world = try GuardWorld()
        try world.pair()
        let signatures = world.signer.signatures
        try world.revokeAll()
        guard case .disconnected(retryAt: _?) = world.phone.status else {
            return XCTFail("the revocation closed the connection like any other loss")
        }
        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.signer.signatures, signatures + 1)
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: nil))
        XCTAssertEqual(world.phone.problem, "The station closed the connection after checking this phone: the "
                       + "supervisor may have revoked it. Ask them, then tap Connect.")
        world.clock.advance(by: 600)
        world.tick()
        XCTAssertEqual(world.signer.signatures, signatures + 1, "no more Face ID until the guard taps Connect")
    }

    /// Face ID took longer than the station's 10 seconds for a handshake, so the station closed the
    /// connection after the phone signed. That is not a refusal: the phone tries again.
    func testSlowFaceIDIsNotARefusal() throws {
        let world = try GuardWorld()
        try world.pair()
        world.cut()
        world.signer.onSign = { [unowned world] in
            world.holdToStation = true
            world.clock.advance(by: 11)
        }
        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.phone.status, .connecting, "signed, but the identity hasn't arrived")
        world.signer.onSign = nil
        world.tick()
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: world.clock.now.addingTimeInterval(4)))
        XCTAssertEqual(world.phone.problem, "The station stopped waiting for this phone (more than 10 seconds, "
                       + "often a slow Face ID). The phone will try again.")
        world.holdToStation = false
        world.clock.advance(by: 4)
        world.tick()
        XCTAssertEqual(world.phone.status, .ready)
    }

    /// A connection that never opens is given up after 15 s, and tried again later.
    func testConnectionThatNeverOpensIsGivenUp() throws {
        let world = try GuardWorld()
        try world.pair()
        world.cut()
        world.connectionHangs = true
        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.phone.status, .connecting)
        world.clock.advance(by: 15)
        world.tick()
        XCTAssertEqual(world.phone.status, .connecting)
        world.clock.advance(by: 1)
        world.tick()
        guard case .disconnected(retryAt: _?) = world.phone.status else {
            return XCTFail("given up, tried again later")
        }
        XCTAssertTrue(world.phone.problem?.hasPrefix("The station was not found") == true)
    }

    /// Another Mac answering with the station's name can't sign with the pinned key: refused before
    /// the guard is asked for Face ID.
    func testFakeStationIsRefused() throws {
        let world = try GuardWorld()
        try world.pair()
        world.cut()
        world.strangers["QR Rounds station"] = try StationController(
            stationKey: P256.Signing.PrivateKey(), serviceName: "QR Rounds station", now: { world.clock.now })
        let signatures = world.signer.signatures
        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.phone.problem, LinkError.badStationSignature.description)
        guard case .disconnected(retryAt: _?) = world.phone.status else {
            return XCTFail("disconnected, tries again later")
        }
        XCTAssertEqual(world.signer.signatures, signatures, "no Face ID for a fake station")
    }

    /// The connection ends with a scan on its way: before it was sent, nothing was sent; after, the
    /// guard is told it may not count.
    func testConnectionLostDuringAScan() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        try world.pair()
        let code = try world.checkpointCode(gate.id)

        world.phoneDoes { $0.scan(code: code) }
        world.cut()
        XCTAssertEqual(world.phone.lastOutcome, .notSent("The connection ended: nothing was sent. Scan again when connected."))
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertNil(world.lastStationScan, "a position arriving late sends nothing")

        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.phone.status, .ready)
        world.phoneDoes { $0.scan(code: code) }
        world.run(world.phone.positionRead(nil))
        world.cut()
        XCTAssertEqual(world.phone.lastOutcome, .noAnswer(
            "The connection ended before the station answered: this scan may not count. Scan Gate again when connected."))
        guard case .disconnected = world.phone.status else {
            return XCTFail("disconnected")
        }
    }

    /// A connection can die without either side noticing (Wi-Fi gone, the TCP connection still open).
    /// A scan without an answer after 10 seconds is in doubt: the phone says so, closes the
    /// connection and connects again with a new handshake. Otherwise "Scan checkpoint" would wait for
    /// good.
    func testScanWithoutAnAnswerIsGivenUp() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        try world.pair()
        let code = try world.checkpointCode(gate.id)

        world.holdToStation = true
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        world.clock.advance(by: Double(GuardController.answerTimeout))
        world.tick()
        XCTAssertEqual(world.phone.status, .scanning(checkpoint: "Gate"), "10 seconds are allowed")

        world.clock.advance(by: 1)
        world.tick()
        XCTAssertEqual(world.phone.lastOutcome, .noAnswer(
            "The connection ended before the station answered: this scan may not count. Scan Gate again when connected."))
        XCTAssertEqual(world.phone.problem, "The station didn't answer the scan within 10 seconds, so the connection "
            + "is in doubt. The phone will connect again.")
        guard case .disconnected(retryAt: .some) = world.phone.status else {
            return XCTFail("tries again on its own")
        }
        XCTAssertNil(world.lastStationScan, "the scan was lost with the connection")

        world.holdToStation = false
        world.clock.advance(by: 2)
        world.tick()
        XCTAssertEqual(world.phone.status, .ready, "a new connection, with a new handshake")
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        guard case .accepted = world.phone.lastOutcome else {
            return XCTFail("scanned again")
        }
        XCTAssertEqual(world.phone.counter, 2, "the lost scan's counter is never used again")
    }

    /// After a restart the phone goes on with its saved counter. A phone that lost its counter would
    /// have its scans refused as replays: that's why it is saved.
    func testRestartKeepsTheCounter() throws {
        let world = try GuardWorld()
        let gate = try world.station.addCheckpoint(name: "Gate")
        try world.pair()
        let code = try world.checkpointCode(gate.id)
        for _ in 0..<2 {
            world.phoneDoes { $0.scan(code: code) }
            world.phoneDoes { $0.positionRead(nil) }
        }
        world.cut()

        let clock = world.clock
        world.phone = GuardController(signer: world.signer, store: world.store, pairing: world.store.pairing,
                                      counter: try XCTUnwrap(world.store.counter), now: { clock.now })
        XCTAssertEqual(world.phone.status, .disconnected(retryAt: nil))
        world.phoneDoes { $0.connect() }
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .accepted("Accepted: Gate. " + noGPS))
        XCTAssertEqual(world.phone.counter, 3)

        world.cut()
        world.phone = GuardController(signer: world.signer, store: world.store, pairing: world.store.pairing,
                                      counter: 0, now: { clock.now })
        world.phoneDoes { $0.connect() }
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .refused(ScanRejection.counterRollback.description))

        // A saved counter at its very last value is refused on the phone, before Face ID.
        world.cut()
        world.phone = GuardController(signer: world.signer, store: world.store, pairing: world.store.pairing,
                                      counter: .max, now: { clock.now })
        world.phoneDoes { $0.connect() }
        let signatures = world.signer.signatures
        world.phoneDoes { $0.scan(code: code) }
        world.phoneDoes { $0.positionRead(nil) }
        XCTAssertEqual(world.phone.lastOutcome, .notSent(
            "This phone has used all its scan numbers: unpair it, then pair it again."))
        XCTAssertEqual(world.signer.signatures, signatures)
        XCTAssertEqual(world.phone.counter, .max)
    }

    // MARK: Pairing problems

    func testRejectedPairingSavesNothing() throws {
        let world = try GuardWorld()
        world.run(try world.phone.startPairing(code: world.pairingCodeText(), guardName: "Guard One"))
        world.deliver()
        world.reject()
        XCTAssertEqual(world.phone.status, .notPaired)
        XCTAssertEqual(world.phone.problem, LinkError.pairingRejected.description)
        XCTAssertNil(world.phone.pairing)
        XCTAssertNil(world.store.pairing)
    }

    /// The supervisor approved, but the answer was lost: the phone asks with a normal connection. If
    /// the station never approved it, the guard is told to pair again.
    func testLostApprovalCanBeChecked() throws {
        let world = try GuardWorld()
        world.run(try world.phone.startPairing(code: world.pairingCodeText(), guardName: "Guard One"))
        world.deliver()
        world.dropToPhone = true
        world.approve()
        world.cut()
        XCTAssertEqual(world.phone.status, .pairingUnconfirmed)
        XCTAssertNil(world.store.pairing)
        XCTAssertEqual(world.station.guards.count, 1, "the station has the phone")

        world.dropToPhone = false
        world.phoneDoes { $0.checkPairing() }
        XCTAssertEqual(world.phone.status, .ready)
        XCTAssertEqual(world.store.pairing?.guardName, "Guard One")
        XCTAssertEqual(world.store.counter, 0)

        // Never approved: the station doesn't know the phone. While it can't be reached, or if the
        // guard cancels Face ID, the question stays open.
        let other = try GuardWorld()
        other.run(try other.phone.startPairing(code: other.pairingCodeText(), guardName: "Guard Two"))
        other.deliver()
        other.cut()
        XCTAssertEqual(other.phone.status, .pairingUnconfirmed)
        other.stationReachable = false
        other.phoneDoes { $0.checkPairing() }
        XCTAssertEqual(other.phone.status, .pairingUnconfirmed)
        XCTAssertTrue(other.phone.problem?.hasPrefix("The station was not found") == true)
        other.stationReachable = true
        other.signer.cancels = true
        other.phoneDoes { $0.checkPairing() }
        XCTAssertEqual(other.phone.status, .pairingUnconfirmed)
        XCTAssertEqual(other.phone.problem, LinkError.guardSigningFailed.description)
        other.signer.cancels = false
        other.phoneDoes { $0.checkPairing() }
        XCTAssertEqual(other.phone.status, .notPaired)
        XCTAssertEqual(other.phone.problem, "The station did not accept this phone: pair again.")
        XCTAssertNil(other.store.pairing)

        // Or the guard gives up.
        let third = try GuardWorld()
        third.run(try third.phone.startPairing(code: third.pairingCodeText(), guardName: "Guard Three"))
        third.deliver()
        third.cut()
        third.phoneDoes { $0.cancelPairing() }
        XCTAssertEqual(third.phone.status, .notPaired)
        third.phoneDoes { $0.checkPairing() }
        XCTAssertEqual(third.phone.status, .notPaired)
    }

    /// A fake Mac with the station's name answers the pairing: its hello is refused (it can't sign
    /// with the key in the pairing code) before Face ID and before any comparison code, so nothing
    /// is pending and the guard just scans the code again.
    func testFakeStationDuringPairingIsRefused() throws {
        let world = try GuardWorld()
        let text = world.pairingCodeText()
        world.strangers["QR Rounds station"] = try StationController(
            stationKey: P256.Signing.PrivateKey(), serviceName: "QR Rounds station", now: { world.clock.now })
        world.run(try world.phone.startPairing(code: text, guardName: "Guard One"))
        world.deliver()
        XCTAssertEqual(world.phone.status, .notPaired)
        XCTAssertEqual(world.phone.problem, LinkError.badStationSignature.description)
        XCTAssertEqual(world.signer.signatures, 0, "no Face ID")
        XCTAssertNil(world.connection)
    }

    /// The station closes a pairing after the comparison code (a used or wrong code, or the 2
    /// minutes ran out): the phone can't tell, so it asks with `checkPairing()`, and the station,
    /// which doesn't know the phone, closes that connection too.
    func testPairingClosedAfterTheCodeIsChecked() throws {
        let world = try GuardWorld()
        let text = world.pairingCodeText()
        world.run(try world.phone.startPairing(code: text, guardName: "Guard One"))
        world.deliver()
        world.cut()

        // The same code from another phone: the station refuses it (one attempt per code).
        let second = try GuardWorld()
        second.station = world.station
        second.run(try second.phone.startPairing(code: text, guardName: "Guard Two"))
        second.deliver()
        XCTAssertEqual(second.phone.status, .pairingUnconfirmed)
        XCTAssertTrue(second.station.pendingPairings.isEmpty)
        second.phoneDoes { $0.checkPairing() }
        XCTAssertEqual(second.phone.status, .notPaired)
        XCTAssertEqual(second.phone.problem, "The station did not accept this phone: pair again.")
        XCTAssertNil(second.store.pairing)
    }

    /// The pairing code and the name are checked before anything is sent.
    func testPairingInputIsChecked() throws {
        let world = try GuardWorld()
        XCTAssertThrowsError(try world.phone.startPairing(code: "hello", guardName: "Guard One")) {
            XCTAssertEqual($0 as? PairingCodeError, .notAPairingCode)
        }
        let text = world.pairingCodeText()
        XCTAssertThrowsError(try world.phone.startPairing(code: text, guardName: " ")) {
            XCTAssertEqual($0 as? PairedGuardsError, .invalidName)
        }
        world.clock.advance(by: PairingCode.lifetime + 1)
        XCTAssertThrowsError(try world.phone.startPairing(code: text, guardName: "Guard One")) {
            XCTAssertEqual($0 as? PairingCodeError, .expired)
        }
        XCTAssertEqual(world.phone.status, .notPaired)

        try world.pair()
        XCTAssertThrowsError(try world.phone.startPairing(code: world.pairingCodeText(), guardName: "Guard One")) {
            XCTAssertEqual($0 as? GuardControllerError, .alreadyPaired)
        }
        XCTAssertEqual(world.phone.status, .ready)
        // Unpairing is not a cancelled pairing: the app deletes the key and the saved state instead.
        world.phoneDoes { $0.cancelPairing() }
        XCTAssertEqual(world.phone.status, .ready)
        XCTAssertNotNil(world.phone.pairing)
    }

    /// If the pairing can't be saved, the phone disconnects and stays unpaired.
    func testPairingThatCantBeSavedIsDropped() throws {
        let world = try GuardWorld()
        world.store.failPairing = true
        try world.pair()
        XCTAssertEqual(world.phone.status, .notPaired)
        XCTAssertNil(world.phone.pairing)
        XCTAssertTrue(world.phone.problem?.hasPrefix("The phone couldn't save the pairing.") == true)
        XCTAssertNil(world.connection, "disconnected")
    }

    // MARK: Saved state

    func testSavedStateIsCheckedWhenReadBack() throws {
        let key = P256.Signing.PrivateKey().publicKey
        let pairing = try GuardPairing(stationKey: key, serviceName: "QR Rounds 1A2B", guardName: "Guard One")
        let data = try JSONEncoder().encode(pairing)
        XCTAssertEqual(try JSONDecoder().decode(GuardPairing.self, from: data), pairing)

        func decode(key: Data, service: String = "QR Rounds 1A2B", name: String = "Guard One") -> Error? {
            let object: [String: Any] = ["stationKey": key.base64EncodedString(), "serviceName": service,
                                         "guardName": name]
            do {
                let json = try JSONSerialization.data(withJSONObject: object)
                _ = try JSONDecoder().decode(GuardPairing.self, from: json)
                return nil
            } catch {
                return error
            }
        }
        let keyBytes = key.x963Representation
        XCTAssertNil(decode(key: keyBytes))
        XCTAssertNotNil(decode(key: keyBytes.prefix(64)), "cut short")
        XCTAssertNotNil(decode(key: key.compressedRepresentation), "only the 65-byte form is saved")
        var offCurve = keyBytes
        offCurve[64] ^= 1
        XCTAssertNotNil(decode(key: offCurve), "not a point on the curve")
        XCTAssertNotNil(decode(key: keyBytes, service: ""))
        XCTAssertNotNil(decode(key: keyBytes, service: "QR\u{7}Rounds"))
        XCTAssertNotNil(decode(key: keyBytes, name: " "))
        XCTAssertNotNil(decode(key: keyBytes, name: String(repeating: "a", count: 61)))

        XCTAssertEqual(GuardCounter.encode(258), Data([0, 0, 0, 0, 0, 0, 1, 2]))
        XCTAssertEqual(GuardCounter.decode(GuardCounter.encode(.max)), .max)
        XCTAssertEqual(GuardCounter.decode(Data([0, 0, 0, 0, 0, 0, 1, 2])), 258)
        XCTAssertNil(GuardCounter.decode(Data(count: 7)))
        XCTAssertNil(GuardCounter.decode(Data(count: 9)))
        XCTAssertEqual(GuardCounter.decode(Data([9, 0, 0, 0, 0, 0, 0, 0, 1, 2]).dropFirst(2)), 258,
                       "a slice of a larger buffer")
    }
}
