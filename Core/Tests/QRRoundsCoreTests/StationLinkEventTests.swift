import XCTest
import CryptoKit
@testable import QRRoundsCore

/// What the station link tells the app when a connection closes, and what phase 3 added to it:
/// the pairing screen can be closed, a guard can be renamed, counters survive a restart.
final class StationLinkEventTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private let guardOne = SoftwareSigner()

    private func makeNetwork() throws -> TestNetwork {
        try TestNetwork(clock: clock)
    }

    /// Every connection the station closes comes with one event saying what it was and why.
    func testEveryClosedConnectionSaysWhy() throws {
        let net = try makeNetwork()

        // Refused before any guard is known: a bad hello, an unknown phone, a handshake too slow.
        let garbage = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.stationClosed[garbage], .unknownPhone)
        XCTAssertEqual(net.stationEvents.last, .connectionRefused(garbage, .unknownPhone))
        // Raw connections get numbers far from the test network's own (1, 2, 3…).
        let slow = 100
        net.apply(net.station.connectionOpened(slow))
        clock.advance(by: Handshake.timeout + 1)
        net.tick()
        XCTAssertEqual(net.stationEvents.last, .connectionRefused(slow, .handshakeTimeout))
        net.apply(net.station.connectionOpened(101))
        net.apply(net.station.received(Data([0, 0, 0, 1, 0xFF]), on: 101))
        let reason = try XCTUnwrap(net.stationClosed[101])
        XCTAssertEqual(net.stationEvents.last, .connectionRefused(101, reason))

        // A phone that leaves during the handshake: nothing to report.
        net.apply(net.station.connectionOpened(102))
        let before = net.stationEvents.count
        net.disconnect(102)
        XCTAssertEqual(net.stationEvents.count, before)

        // A pairing attempt that fails, or a pairing left waiting: `pairingFailed`.
        let pairing = net.connect(try net.pairingLink(guardOne))
        net.disconnect(pairing)
        XCTAssertEqual(net.stationEvents.last, .pairingFailed(pairing, .connectionLost))
        let rejected = net.connect(try net.pairingLink(guardOne))
        net.reject(rejected)
        XCTAssertEqual(net.stationEvents.last, .pairingFailed(rejected, .pairingRejected))
        let timedOut = net.connect(try net.pairingLink(guardOne))
        clock.advance(by: StationLink.approvalTimeout + 1)
        net.tick()
        XCTAssertEqual(net.stationEvents.last, .pairingFailed(timedOut, .approvalTimeout))
        let late = net.connect(try net.pairingLink(guardOne))
        clock.advance(by: StationLink.approvalTimeout + 1)
        net.approve(late)
        XCTAssertEqual(net.stationEvents.last, .pairingFailed(late, .approvalTimeout))

        // A connected guard: `guardDisconnected`, with the reason.
        let paired = try net.pair(guardOne)
        let record = try XCTUnwrap(net.station.guards.all.first)
        net.disconnect(paired)
        XCTAssertEqual(net.stationEvents.last, .guardDisconnected(record, .connectionLost))
        XCTAssertTrue(net.stationEvents.contains(.guardPaired(record)))
    }

    /// Two pairing attempts by the same phone: the second approval finds it already paired.
    func testSecondApprovalOfTheSamePhoneFails() throws {
        let net = try makeNetwork()
        let first = net.connect(try net.pairingLink(guardOne))
        let second = net.connect(try net.pairingLink(guardOne))
        net.approve(first)
        net.approve(second)
        XCTAssertEqual(net.stationClosed[second], .alreadyPaired)
        XCTAssertEqual(net.stationEvents.last, .pairingFailed(second, .alreadyPaired))
        XCTAssertEqual(net.station.guards.all.count, 1)
        XCTAssertNil(net.stationClosed[first])
    }

    /// Closing the pairing screen stops its code at once, with its own reason.
    func testClosedPairingScreenRefusesItsCode() throws {
        let net = try makeNetwork()
        let link = try net.pairingLink(guardOne)
        net.station.closePairing()
        let id = net.connect(link)
        XCTAssertEqual(net.stationClosed[id], .pairingClosed)
        XCTAssertEqual(net.stationEvents, [.pairingCodeUsed, .pairingFailed(id, .pairingClosed)])
        XCTAssertTrue(net.station.guards.all.isEmpty)
        // The next code works.
        XCTAssertNoThrow(try net.pair(guardOne))
        XCTAssertEqual(net.station.guards.all.count, 1)
        // Closing with no code on screen changes nothing.
        net.station.closePairing()
        net.station.closePairing()
    }

    /// A renamed guard's open connection uses the new name at once.
    func testRenameReachesTheOpenConnection() throws {
        let net = try makeNetwork()
        let gate = try net.station.checkpoints.add(name: "Gate")
        let id = try net.pair(guardOne)
        let renamed = try net.station.renameGuard(id: guardOne.publicKey.x963Representation, to: "Guard 1")
        try net.scan(on: id, gate, signer: guardOne, counter: 1)
        guard case let .scanChecked(record, verdict)? = net.stationEvents.last else {
            return XCTFail("the scan was checked")
        }
        XCTAssertEqual(record, renamed)
        XCTAssertNotNil(accepted(verdict))
        XCTAssertEqual(net.station.connectedGuards, [renamed])
    }

    /// The counters of paired phones only are kept, and restored after a restart.
    func testCountersSurviveARestart() throws {
        let net = try makeNetwork()
        let gate = try net.station.checkpoints.add(name: "Gate")
        let guardTwo = SoftwareSigner()
        let one = try net.pair(guardOne)
        let two = try net.pair(guardTwo, name: "Guard Two")
        try net.scan(on: one, gate, signer: guardOne, counter: 5)
        try net.scan(on: two, gate, signer: guardTwo, counter: 9)
        XCTAssertEqual(net.station.lastCounters, [guardOne.publicKey.x963Representation: 5,
                                                  guardTwo.publicKey.x963Representation: 9])
        net.apply(try net.station.revoke(guardID: guardTwo.publicKey.x963Representation))
        XCTAssertEqual(net.station.lastCounters, [guardOne.publicKey.x963Representation: 5])

        // A restart: the same key, the saved state, plus a counter for a phone that is not paired.
        let stranger = SoftwareSigner()
        let restarted = try StationLink(stationKey: net.stationKey, serviceName: "QR Rounds station",
                                        checkpoints: net.station.checkpoints, guards: net.station.guards,
                                        lastCounters: [guardOne.publicKey.x963Representation: 5,
                                                       stranger.publicKey.x963Representation: 3],
                                        now: { [clock] in clock.now })
        XCTAssertEqual(restarted.lastCounters, [guardOne.publicKey.x963Representation: 5])
        net.station = restarted
        // The unpaired phone's counter was not restored: once paired, its first scan counts.
        let strangerID = try net.pair(stranger, name: "Guard Three")
        try net.scan(on: strangerID, gate, signer: stranger, counter: 1)
        XCTAssertEqual(net.lastResult(strangerID)?.accepted, true)
        // The paired phone's counter was: an old number is refused.
        let again = net.connect(try net.reconnectLink(guardOne))
        try net.scan(on: again, gate, signer: guardOne, counter: 5)
        XCTAssertEqual(net.lastResult(again)?.message, ScanRejection.counterRollback.description)
    }

    func testCheckpointCodeIsSignedByTheStation() throws {
        let net = try makeNetwork()
        let gate = try net.station.checkpoints.add(name: "Gate")
        let code = try net.station.checkpointCode(for: gate.id)
        XCTAssertEqual(try CheckpointCode.verify(code, stationKey: net.stationKey.publicKey), gate)
        XCTAssertThrowsError(try net.station.checkpointCode(for: "CP-2")) {
            XCTAssertEqual($0 as? CheckpointRegistryError, .unknownCheckpoint)
        }
    }

    /// After a restart, the verifier compares a phone's next counter with the restored one.
    func testVerifierRestoresCounters() throws {
        let station = TestStation(clock: clock)
        let gate = try station.registry.add(name: "Gate")
        var verifier = ScanVerifier(stationKey: station.key.publicKey, now: { [clock] in clock.now })
        verifier.restore(lastCounters: [guardOne.publicKey.x963Representation: 7])
        XCTAssertEqual(verifier.lastCounters, [guardOne.publicKey.x963Representation: 7])
        func scan(_ counter: UInt64) throws -> ScanVerdict {
            let draft = try ScanDraft.make(checkpointCode: try station.code(for: gate), stationKey: station.key.publicKey,
                                           challenge: verifier.issueChallenge(for: guardOne.publicKey), location: nil,
                                           counter: counter, now: clock.now)
            return verifier.verify(try draft.signed(with: guardOne), guardKey: guardOne.publicKey,
                                   registry: station.registry)
        }
        XCTAssertEqual(rejection(try scan(7)), .counterRollback)
        XCTAssertEqual(accepted(try scan(8))?.warnings, [.noLocation])
        XCTAssertEqual(accepted(try scan(10))?.warnings, [.skippedCounters(1), .noLocation])
        XCTAssertEqual(verifier.lastCounters, [guardOne.publicKey.x963Representation: 10])
    }
}
