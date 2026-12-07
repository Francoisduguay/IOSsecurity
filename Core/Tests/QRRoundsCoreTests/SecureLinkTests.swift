import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The whole secure link in memory: `PhoneLink` and `StationLink` talking through `TestNetwork`.
/// First the normal run, then the attacks from the plan (phase 2), then the limits (denial of service).
final class SecureLinkTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private let guardOne = SoftwareSigner()

    private func makeNetwork() throws -> TestNetwork {
        try TestNetwork(clock: clock)
    }

    private func bareStation(guards: PairedGuards = PairedGuards()) throws -> StationLink {
        try StationLink(stationKey: P256.Signing.PrivateKey(), serviceName: "QR Rounds station", guards: guards,
                        now: { [clock] in clock.now })
    }

    /// The bytes 2..<67 of a hello frame's payload: its ephemeral public key.
    private let ephemeralKeyRange = (Frame.headerSize + 2)..<(Frame.headerSize + 2 + Handshake.publicKeySize)

    // MARK: The full run

    /// Pairing with approval, several scans (one refused), then a reconnection and another scan.
    func testPairingScansAndReconnection() throws {
        let net = try makeNetwork()
        let entrance = try net.station.checkpoints.add(name: "Main entrance")
        let garage = try net.station.checkpoints.add(name: "Garage")

        // 1. Pairing: the phone scanned the code on the station's screen, and connects.
        let first = net.connect(try net.pairingLink(guardOne))
        let request = try XCTUnwrap(net.pairingRequests.first)
        XCTAssertEqual(request.id, first)
        XCTAssertEqual(request.name, "Guard One")
        // Both screens show the same 6-digit code: the supervisor compares them before approving.
        XCTAssertEqual(net.comparisonCode(first), request.code)
        XCTAssertEqual(request.code.count, 6)
        XCTAssertTrue(request.code.allSatisfy { ("0"..."9").contains($0) })
        // Nothing is registered before the approval, and the phone can't scan yet.
        XCTAssertTrue(net.station.guards.all.isEmpty)
        XCTAssertNil(net.phones[first]?.link.challenge)
        let early = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 64))
        XCTAssertThrowsError(try net.send(early, on: first)) { error in
            XCTAssertEqual(error as? PhoneLinkError, .notReadyToScan)
        }

        net.approve(first)
        let record = try XCTUnwrap(net.station.guards.all.first)
        XCTAssertEqual(record.name, "Guard One")
        XCTAssertEqual(record.id, guardOne.publicKey.x963Representation)
        XCTAssertEqual(net.events(first), [.comparisonCode(request.code), .paired, .readyToScan])
        XCTAssertTrue(net.stationEvents.contains(.guardPaired(record)))
        XCTAssertEqual(net.station.connectedGuards, [record])

        // 2. Scans: two accepted, then one refused (its scan number didn't go up). A refused scan
        //    doesn't close the connection, and every answer brings a new challenge.
        let firstChallenge = try XCTUnwrap(net.phones[first]?.link.challenge)
        var challenges: Set<Data> = [firstChallenge]
        try net.scan(on: first, entrance, signer: guardOne, counter: 1)
        XCTAssertEqual(net.lastResult(first),
                       ScanResultMessage(accepted: true,
                                         message: "Accepted: Main entrance. The phone had no GPS position for this scan.",
                                         nextChallenge: try XCTUnwrap(net.phones[first]?.link.challenge)))
        challenges.insert(try XCTUnwrap(net.phones[first]?.link.challenge))
        try net.scan(on: first, garage, signer: guardOne, counter: 2)
        XCTAssertEqual(net.lastResult(first)?.message.hasPrefix("Accepted: Garage."), true)
        challenges.insert(try XCTUnwrap(net.phones[first]?.link.challenge))
        try net.scan(on: first, garage, signer: guardOne, counter: 2)
        XCTAssertEqual(net.lastResult(first)?.accepted, false)
        XCTAssertEqual(net.lastResult(first)?.message, ScanRejection.counterRollback.description)
        challenges.insert(try XCTUnwrap(net.phones[first]?.link.challenge))
        XCTAssertEqual(challenges.count, 4)
        XCTAssertNil(net.phones[first]?.closed)
        XCTAssertNil(net.stationClosed[first])

        // The station logs every verdict, with the guard and the signed report.
        let verdicts = net.stationEvents.compactMap { event -> ScanVerdict? in
            guard case let .scanChecked(guardRecord, verdict) = event, guardRecord == record else { return nil }
            return verdict
        }
        XCTAssertEqual(verdicts.map { accepted($0)?.checkpoint.name }, ["Main entrance", "Garage", nil])
        XCTAssertEqual(verdicts.last.flatMap(rejection), .counterRollback)

        // 3. The guard walks out of Wi-Fi range, then comes back: a new handshake, no pairing.
        net.disconnect(first)
        XCTAssertEqual(net.stationEvents.last, .guardDisconnected(record, .connectionLost))
        XCTAssertTrue(net.station.connectedGuards.isEmpty)
        let second = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.events(second), [.readyToScan])
        XCTAssertEqual(net.stationEvents.last, .guardConnected(record))
        try net.scan(on: second, entrance, signer: guardOne, counter: 3)
        XCTAssertEqual(net.lastResult(second)?.accepted, true)
        XCTAssertEqual(net.pairingRequests.count, 1)
    }

    /// Every connection makes new ephemeral keys, so new session keys: a frame from one connection is
    /// refused on another, even with the right message number.
    func testEveryConnectionHasNewSessionKeys() throws {
        let net = try makeNetwork()
        let first = try net.pair(guardOne)
        net.disconnect(first)
        let second = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.events(second), [.readyToScan])
        for toStation in [true, false] {
            let firstHello = try XCTUnwrap(net.frames(on: first, toStation: toStation).first)
            let secondHello = try XCTUnwrap(net.frames(on: second, toStation: toStation).first)
            XCTAssertNotEqual(firstHello[ephemeralKeyRange], secondHello[ephemeralKeyRange])
        }

        // A third connection, where a man-in-the-middle puts connection 2's identity (message 0 too)
        // in place of the phone's.
        let oldIdentity = try XCTUnwrap(net.frames(on: second, toStation: true).dropFirst().first)
        var phoneFrames = 0
        net.intercept = { packet in
            guard packet.toStation else { return packet.bytes }
            phoneFrames += 1
            return phoneFrames == 2 ? oldIdentity : packet.bytes
        }
        let third = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.stationClosed[third], .tamperedMessage)

        // A fourth, where it puts connection 2's first challenge (message 0 too) in place of the station's.
        let oldChallenge = try XCTUnwrap(net.frames(on: second, toStation: false).dropFirst().first)
        var stationFrames = 0
        net.intercept = { packet in
            guard !packet.toStation else { return packet.bytes }
            stationFrames += 1
            return stationFrames == 2 ? oldChallenge : packet.bytes
        }
        let fourth = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.phones[fourth]?.closed, .tamperedMessage)
        XCTAssertNil(net.phones[fourth]?.link.challenge)
    }

    /// The network may cut frames anywhere: the whole run works when every byte arrives alone.
    func testWorksWhenBytesArriveOneByOne() throws {
        let net = try makeNetwork()
        net.byteByByte = true
        let entrance = try net.station.checkpoints.add(name: "Main entrance")
        let id = try net.pair(guardOne)
        try net.scan(on: id, entrance, signer: guardOne, counter: 1)
        XCTAssertEqual(net.lastResult(id)?.accepted, true)
    }

    // MARK: Spoofing: a fake station, a man-in-the-middle

    /// A fake Mac on the network answers with its own key. The phone, which pinned the real station's
    /// key, refuses before sending anything about the guard, and before asking for Face ID.
    func testFakeStationIsRefused() throws {
        let real = try makeNetwork()
        let fake = try TestNetwork(clock: clock)
        let signer = CountingSigner()
        // Reconnection: the phone knows the real station's key from its pairing.
        let reconnect = fake.connect(try PhoneLink(connectingTo: real.station.stationPublicKey, guardName: "Guard One",
                                                   signer: signer, now: { [clock] in clock.now }))
        // First pairing: the key comes from the QR code on the real station's screen.
        let pairing = fake.connect(try PhoneLink(pairingWith: try real.scannedPairingCode(), guardName: "Guard One",
                                                 signer: signer, now: { [clock] in clock.now }))
        for id in [reconnect, pairing] {
            XCTAssertEqual(fake.phones[id]?.closed, .badStationSignature)
            // Only the hello went out: no identity, no pairing proof, no comparison code.
            XCTAssertEqual(fake.frames(on: id, toStation: true).count, 1)
            XCTAssertEqual(fake.events(id), [])
        }
        XCTAssertEqual(signer.count, 0)
    }

    /// A man-in-the-middle swaps the ephemeral keys for its own, in one direction or both, to read
    /// the traffic. The station's signature covers both keys (the transcript): the phone refuses.
    func testSwappedEphemeralKeysAreRefused() throws {
        let attackerKey = P256.KeyAgreement.PrivateKey().publicKey.x963Representation
        for (swapHello, swapStationHello) in [(true, false), (false, true), (true, true)] {
            let net = try makeNetwork()
            let signer = CountingSigner()
            var seen = (toStation: 0, toPhone: 0)
            net.intercept = { [ephemeralKeyRange] packet in
                if packet.toStation { seen.toStation += 1 } else { seen.toPhone += 1 }
                let isHello = packet.toStation && seen.toStation == 1
                let isStationHello = !packet.toStation && seen.toPhone == 1
                guard (isHello && swapHello) || (isStationHello && swapStationHello) else {
                    return packet.bytes
                }
                var bytes = packet.bytes
                bytes.replaceSubrange(ephemeralKeyRange, with: attackerKey)
                return bytes
            }
            let id = net.connect(try net.pairingLink(signer))
            XCTAssertEqual(net.phones[id]?.closed, .badStationSignature, "\(swapHello) \(swapStationHello)")
            XCTAssertEqual(net.frames(on: id, toStation: true).count, 1)
            XCTAssertEqual(signer.count, 0)
            XCTAssertNil(net.comparisonCode(id))
            // The station never got a pairing attempt: the code on screen still works.
            XCTAssertFalse(net.stationEvents.contains(.pairingCodeUsed))
            XCTAssertEqual(net.station.openConnections, 0)
        }
    }

    // MARK: Pairing secret and comparison code

    /// A phone that didn't see the station's screen guesses the secret: refused, and the code is used up.
    func testWrongPairingSecretIsRefused() throws {
        let net = try makeNetwork()
        let shown = try net.scannedPairingCode()
        let guessed = PairingCode(stationKey: shown.stationKey, serviceName: shown.serviceName,
                                  secret: SecureRandom.bytes(PairingCode.secretSize), expiresAt: shown.expiresAt)
        let intruder = net.connect(try PhoneLink(pairingWith: guessed, guardName: "Intruder", signer: SoftwareSigner(),
                                                 now: { [clock] in clock.now }))
        XCTAssertEqual(net.stationClosed[intruder], .wrongPairingCode)
        XCTAssertTrue(net.pairingRequests.isEmpty)
        XCTAssertTrue(net.station.guards.all.isEmpty)
        XCTAssertEqual(net.stationEvents, [.pairingCodeUsed, .pairingFailed(intruder, .wrongPairingCode)])
        // The station shows a new code, and the old one is refused.
        XCTAssertNotEqual(net.station.pairingCode(), shown)
        let late = net.connect(try PhoneLink(pairingWith: shown, guardName: "Guard One", signer: guardOne,
                                             now: { [clock] in clock.now }))
        XCTAssertEqual(net.stationClosed[late], .pairingCodeUsed)
    }

    /// A code works for 5 minutes. The phone checks before connecting, and the station checks again
    /// (a phone whose clock is behind would still try).
    func testExpiredPairingSecretIsRefused() throws {
        let net = try makeNetwork()
        let code = try net.scannedPairingCode()
        clock.advance(by: PairingCode.lifetime + 1)

        let honest = net.connect(try PhoneLink(pairingWith: code, guardName: "Guard One", signer: guardOne,
                                               now: { [clock] in clock.now }))
        XCTAssertEqual(net.phones[honest]?.closed, .pairingCodeExpired)
        XCTAssertTrue(net.frames(on: honest, toStation: true).isEmpty)

        // 100 seconds behind: inside the 2-minute window, so the hellos pass, but not the code.
        let behind = net.connect(try PhoneLink(pairingWith: code, guardName: "Guard One", signer: guardOne,
                                               now: { [clock] in clock.now.addingTimeInterval(-100) }))
        XCTAssertEqual(net.stationClosed[behind], .pairingCodeExpired)
        XCTAssertTrue(net.station.guards.all.isEmpty)
    }

    /// A code works for ONE attempt: someone who photographed it is refused, and so is a second try
    /// after a rejection.
    func testReusedPairingSecretIsRefused() throws {
        let net = try makeNetwork()
        let code = try net.scannedPairingCode()
        let first = net.connect(try PhoneLink(pairingWith: code, guardName: "Guard One", signer: guardOne,
                                              now: { [clock] in clock.now }))
        let copy = net.connect(try PhoneLink(pairingWith: code, guardName: "Guard Two", signer: SoftwareSigner(),
                                             now: { [clock] in clock.now }))
        XCTAssertEqual(net.stationClosed[copy], .pairingCodeUsed)
        XCTAssertEqual(net.pairingRequests.map { $0.id }, [first])
        // The first attempt is not disturbed.
        net.approve(first)
        XCTAssertEqual(net.station.guards.all.map(\.name), ["Guard One"])

        let guardTwo = SoftwareSigner()
        let next = try net.scannedPairingCode()
        let rejected = net.connect(try PhoneLink(pairingWith: next, guardName: "Guard Two", signer: guardTwo,
                                                 now: { [clock] in clock.now }))
        net.reject(rejected)
        let retry = net.connect(try PhoneLink(pairingWith: next, guardName: "Guard Two", signer: guardTwo,
                                              now: { [clock] in clock.now }))
        XCTAssertEqual(net.stationClosed[retry], .pairingCodeUsed)
        XCTAssertEqual(net.station.guards.all.count, 1)
    }

    /// The comparison code is the same on both screens, and new for every attempt, so a code shown
    /// for someone else's attempt doesn't match the guard's phone.
    func testComparisonCodesMatchAndChangeEveryAttempt() throws {
        let net = try makeNetwork()
        var codes: [String] = []
        for _ in 0..<3 {
            let id = net.connect(try net.pairingLink(guardOne))
            let request = try XCTUnwrap(net.pairingRequests.last)
            XCTAssertEqual(request.id, id)
            XCTAssertEqual(net.comparisonCode(id), request.code)
            codes.append(request.code)
            net.reject(id)
        }
        // Each code comes from its connection's own keys (HKDF): three equal codes happen once in 10^12.
        XCTAssertGreaterThan(Set(codes).count, 1)
    }

    /// The supervisor rejects: the phone is told, the connection closed, nothing registered.
    func testRejectedPairing() throws {
        let net = try makeNetwork()
        let id = net.connect(try net.pairingLink(guardOne))
        net.reject(id)
        XCTAssertEqual(net.phones[id]?.closed, .pairingRejected)
        XCTAssertEqual(net.stationClosed[id], .pairingRejected)
        XCTAssertTrue(net.station.guards.all.isEmpty)
        XCTAssertEqual(net.station.openConnections, 0)
        // A late Approve finds nothing.
        net.approve(id)
        XCTAssertTrue(net.station.guards.all.isEmpty)
    }

    /// A phone that is already paired can't pair again, and two attempts of the same phone can't
    /// both be approved.
    func testPhoneCantPairTwice() throws {
        let net = try makeNetwork()
        _ = try net.pair(guardOne)
        let again = net.connect(try net.pairingLink(guardOne, name: "Another Name"))
        XCTAssertEqual(net.stationClosed[again], .alreadyPaired)
        XCTAssertEqual(net.station.guards.all.map(\.name), ["Guard One"])

        let other = try makeNetwork()
        let one = other.connect(try other.pairingLink(guardOne))
        let two = other.connect(try other.pairingLink(guardOne))
        XCTAssertEqual(other.pairingRequests.count, 2)
        other.approve(one)
        other.approve(two)
        XCTAssertEqual(other.stationClosed[two], .alreadyPaired)
        XCTAssertEqual(other.station.guards.all.count, 1)
    }

    // MARK: Spoofing: an unknown or fake phone

    /// A phone that never paired can't connect without pairing.
    func testUnknownPhoneIsRefused() throws {
        let net = try makeNetwork()
        let id = net.connect(try net.reconnectLink(SoftwareSigner()))
        XCTAssertEqual(net.stationClosed[id], .unknownPhone)
        XCTAssertNil(net.phones[id]?.link.challenge)
        XCTAssertTrue(net.station.connectedGuards.isEmpty)
    }

    /// An attacker's phone claims a guard's public key, but can't sign with it: refused, whether it
    /// connects as that guard or tries to pair with that key.
    func testPhoneClaimingAnotherGuardsKeyIsRefused() throws {
        let net = try makeNetwork()
        let paired = try net.pair(guardOne)
        let impostor = net.connect(try net.reconnectLink(ImpostorSigner(claiming: guardOne.publicKey)))
        XCTAssertEqual(net.stationClosed[impostor], .badGuardSignature)
        XCTAssertNil(net.stationClosed[paired])
        XCTAssertEqual(net.station.connectedGuards.count, 1)

        let victim = SoftwareSigner()
        let pairing = net.connect(try net.pairingLink(ImpostorSigner(claiming: victim.publicKey), name: "Guard Two"))
        XCTAssertEqual(net.stationClosed[pairing], .badGuardSignature)
        XCTAssertEqual(net.station.guards.all.count, 1)
    }

    /// A hacked phone replays its handshake signature from an earlier connection: it covers the old
    /// transcript, with the station's old challenge, so the station refuses it.
    func testGuardSignatureOverAnOldChallengeIsRefused() throws {
        let net = try makeNetwork()
        let signer = ReplayingSigner(SoftwareSigner())
        let first = try net.pair(signer)
        net.disconnect(first)
        signer.replay = true
        let second = net.connect(try net.reconnectLink(signer))
        XCTAssertEqual(net.stationClosed[second], .badGuardSignature)
        XCTAssertTrue(net.station.connectedGuards.isEmpty)
    }

    /// The guard cancels Face ID during the handshake: nothing is sent, the connection is closed.
    func testCancelledFaceIDSendsNothing() throws {
        let net = try makeNetwork()
        let id = net.connect(try net.reconnectLink(CancellingSigner()))
        XCTAssertEqual(net.phones[id]?.closed, .guardSigningFailed)
        XCTAssertEqual(net.frames(on: id, toStation: true).count, 1)
        XCTAssertEqual(net.station.openConnections, 0)
    }

    /// A scan signed by another key, on a guard's connection, is refused; the guard's own scan then passes.
    func testScanSignedWithAnotherKeyIsRefused() throws {
        let net = try makeNetwork()
        let entrance = try net.station.checkpoints.add(name: "Main entrance")
        let id = try net.pair(guardOne)
        try net.send(try net.signedScan(on: id, entrance, signer: SoftwareSigner(), counter: 1), on: id)
        XCTAssertEqual(net.lastResult(id)?.accepted, false)
        XCTAssertEqual(net.lastResult(id)?.message, ScanRejection.badSignature.description)
        try net.scan(on: id, entrance, signer: guardOne, counter: 1)
        XCTAssertEqual(net.lastResult(id)?.accepted, true)
    }

    // MARK: Tampering: replayed, reordered, changed, oversized or late frames

    /// A frame sent again is refused by its message number, in both directions.
    func testReplayedFrameIsRefused() throws {
        let net = try makeNetwork()
        let entrance = try net.station.checkpoints.add(name: "Main entrance")
        let first = try net.pair(guardOne)
        let record = try XCTUnwrap(net.station.guards.all.first)
        try net.scan(on: first, entrance, signer: guardOne, counter: 1)
        let scanFrame = try XCTUnwrap(net.frames(on: first, toStation: true).last)
        net.inject(scanFrame, toStation: true, on: first)
        XCTAssertEqual(net.stationClosed[first], .replayedMessage)
        XCTAssertEqual(net.stationEvents.last, .guardDisconnected(record, .replayedMessage))
        // The station checked the scan once only.
        XCTAssertEqual(net.stationEvents.filter { if case .scanChecked = $0 { return true }; return false }.count, 1)

        let second = net.connect(try net.reconnectLink(guardOne))
        try net.scan(on: second, entrance, signer: guardOne, counter: 2)
        let resultFrame = try XCTUnwrap(net.frames(on: second, toStation: false).last)
        net.inject(resultFrame, toStation: false, on: second)
        XCTAssertEqual(net.phones[second]?.closed, .replayedMessage)
        XCTAssertNil(net.phones[second]?.link.challenge)
    }

    /// A man-in-the-middle holds a frame back and delivers the next one first (or drops it): refused.
    func testReorderedOrDroppedFrameIsRefused() throws {
        let net = try makeNetwork()
        let id = net.connect(try net.pairingLink(guardOne))
        // On approval the station sends "approved" (message 0), then a challenge (message 1).
        var held: Data?
        net.intercept = { packet in
            guard let earlier = held else {
                held = packet.bytes
                return nil
            }
            return packet.bytes + earlier
        }
        net.approve(id)
        XCTAssertEqual(net.phones[id]?.closed, .missingMessage)
        XCTAssertNil(net.phones[id]?.link.challenge)

        // Toward the station: a hand-made phone's message 1 arrives before its message 0.
        var guards = PairedGuards()
        try guards.add(try GuardRecord(name: "Guard One", publicKey: guardOne.publicKey))
        var station = try bareStation(guards: guards)
        var phone = try handMadePhone(on: &station, 1, signer: guardOne)
        _ = try phone.frame(try phone.identity())
        let anyScan = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 64))
        XCTAssertEqual(station.received(try phone.frame(.scan(anyScan)), on: 1), refused(1, .missingMessage))
    }

    /// One bit changed in transit, in either direction, is detected (AES-GCM): the connection closes.
    func testModifiedFrameIsRefused() throws {
        for flipLastByte in [true, false] {
            let net = try makeNetwork()
            let entrance = try net.station.checkpoints.add(name: "Main entrance")
            let id = net.connect(try net.pairingLink(guardOne))
            let flip: (TestNetwork.Packet) -> Data? = { packet in
                var bytes = packet.bytes
                // The tag (last byte), or the ciphertext (just after the 4-byte length and the 8-byte number).
                bytes[flipLastByte ? bytes.count - 1 : Frame.headerSize + 8] ^= 0x01
                return bytes
            }
            // Station to phone: "approved".
            net.intercept = flip
            net.approve(id)
            XCTAssertEqual(net.phones[id]?.closed, .tamperedMessage)
            XCTAssertTrue(net.events(id).allSatisfy { $0 != .paired })

            // Phone to station: a scan.
            net.intercept = nil
            let second = net.connect(try net.reconnectLink(guardOne))
            let scan = try net.signedScan(on: second, entrance, signer: guardOne, counter: 1)
            net.intercept = flip
            try net.send(scan, on: second)
            XCTAssertEqual(net.stationClosed[second], .tamperedMessage)
            XCTAssertNil(net.lastResult(second))
        }
    }

    /// A frame that announces more than 64 KiB is refused from its 4-byte header, before the payload
    /// is read or stored, in both directions.
    func testOversizedFrameIsRefusedFromItsHeader() throws {
        let header = Data(bigEndian: UInt32(Frame.maxPayloadSize + 1))
        var station = try bareStation()
        XCTAssertEqual(station.connectionOpened(1), [])
        XCTAssertEqual(station.received(header, on: 1), refused(1, .frameTooLarge))
        XCTAssertEqual(station.openConnections, 0)

        let net = try makeNetwork()
        let id = try net.pair(guardOne)
        net.inject(header, toStation: false, on: id)
        XCTAssertEqual(net.phones[id]?.closed, .frameTooLarge)
        let second = net.connect(try net.reconnectLink(guardOne))
        net.inject(header, toStation: true, on: second)
        XCTAssertEqual(net.stationClosed[second], .frameTooLarge)
    }

    /// Bad hellos are refused before the station does any work: no ephemeral key, no signature,
    /// no answer. That includes a time more than 2 minutes off, and a hello replayed later.
    func testBadHellosAreRefusedBeforeAnyWork() throws {
        for offset in [-121.0, 121.0] {
            let net = try makeNetwork()
            let id = net.connect(try PhoneLink(connectingTo: net.station.stationPublicKey, guardName: "Guard One",
                                               signer: guardOne, now: { [clock] in clock.now.addingTimeInterval(offset) }))
            XCTAssertEqual(net.stationClosed[id], .staleTimestamp)
            XCTAssertTrue(net.frames(on: id, toStation: false).isEmpty)
        }

        var phone = try PhoneLink(connectingTo: P256.Signing.PrivateKey().publicKey, guardName: "Guard One",
                                  signer: guardOne, now: { [clock] in clock.now })
        guard case let .send(hello)? = phone.start().first else {
            return XCTFail("no hello")
        }
        var otherVersion = hello
        otherVersion[Frame.headerSize] = Handshake.version + 1
        var station = try bareStation()
        _ = station.connectionOpened(1)
        XCTAssertEqual(station.received(otherVersion, on: 1), refused(1, .unsupportedVersion))
        _ = station.connectionOpened(2)
        XCTAssertEqual(station.received(Data([0, 0, 0, 0]), on: 2), refused(2, .malformedMessage))
        _ = station.connectionOpened(3)
        XCTAssertEqual(station.received(Frame.encode(Data(repeating: Handshake.version, count: 40)), on: 3),
                       refused(3, .malformedHandshake))
        // The same hello, replayed 3 minutes later by someone who recorded it.
        clock.advance(by: 180)
        _ = station.connectionOpened(4)
        XCTAssertEqual(station.received(hello, on: 4), refused(4, .staleTimestamp))
    }

    /// A StationHello recorded and replayed 3 minutes later, or a station message held back 121
    /// seconds by a man-in-the-middle, is refused by the phone.
    func testLateStationMessagesAreRefused() throws {
        let net = try makeNetwork()
        let first = try net.pair(guardOne)
        let recorded = try XCTUnwrap(net.frames(on: first, toStation: false).first)
        clock.advance(by: 180)
        var phone = try net.reconnectLink(guardOne)
        _ = phone.start()
        XCTAssertEqual(phone.receive(recorded), [.close(.staleTimestamp)])

        let id = net.connect(try net.pairingLink(SoftwareSigner(), name: "Guard Two"))
        var held = Data()
        net.intercept = { packet in
            held += packet.bytes
            return nil
        }
        net.approve(id)
        net.intercept = nil
        clock.advance(by: 121)
        net.inject(held, toStation: false, on: id)
        XCTAssertEqual(net.phones[id]?.closed, .staleTimestamp)
    }

    // MARK: Messages signed with the wrong key, or at the wrong time

    /// A phone connected to a hand-made station: after the handshake, before any message.
    private func phoneOnHandMadeStation(pairing: Bool = false) throws -> (phone: PhoneLink, station: HandMadeStation) {
        let key = P256.Signing.PrivateKey()
        let now = { [clock] in clock.now }
        var phone: PhoneLink
        if pairing {
            let code = PairingCode(stationKey: key.publicKey, serviceName: "QR Rounds station",
                                   secret: SecureRandom.bytes(PairingCode.secretSize),
                                   expiresAt: PairingCode.expiry(from: clock.now))
            phone = try PhoneLink(pairingWith: code, guardName: "Guard One", signer: guardOne, now: now)
        } else {
            phone = try PhoneLink(connectingTo: key.publicKey, guardName: "Guard One", signer: guardOne, now: now)
        }
        var station = HandMadeStation(key: key, now: now)
        guard case let .send(hello)? = phone.start().first,
              case .send? = phone.receive(try station.answer(hello)).first else {
            throw LinkError.malformedHandshake
        }
        return (phone, station)
    }

    /// `identitySent` turns true once the station's hello is checked and the guard's identity goes
    /// out, and false again when the link fails: the guard's app reads a close after that point as
    /// the station refusing the phone (`GuardController`).
    func testIdentitySentOnlyAfterTheStationsHello() throws {
        var phone = try PhoneLink(connectingTo: P256.Signing.PrivateKey().publicKey, guardName: "Guard One",
                                  signer: guardOne, now: { [clock] in clock.now })
        XCTAssertFalse(phone.identitySent)
        XCTAssertEqual(phone.start().count, 1)
        XCTAssertFalse(phone.identitySent, "only the hello went out")
        for pairing in [false, true] {
            var (linked, _) = try phoneOnHandMadeStation(pairing: pairing)
            XCTAssertTrue(linked.identitySent)
            XCTAssertEqual(linked.receive(Data(repeating: 0xFF, count: 8)), [.close(.frameTooLarge)])
            XCTAssertFalse(linked.identitySent, "closed")
        }
    }

    /// A station message that decrypts, but isn't signed with the pinned station key, is refused:
    /// the session keys alone are not enough to speak for the station.
    func testStationMessageSignedWithAnotherKeyIsRefused() throws {
        var (phone, station) = try phoneOnHandMadeStation()
        XCTAssertEqual(phone.receive(try station.frame(.scanChallenge(SecureRandom.bytes(16)))), [.show(.readyToScan)])

        (phone, station) = try phoneOnHandMadeStation()
        let forged = try station.frame(.scanChallenge(SecureRandom.bytes(16)), signedWith: P256.Signing.PrivateKey())
        XCTAssertEqual(phone.receive(forged), [.close(.badMessageSignature)])
        XCTAssertNil(phone.challenge)
        XCTAssertTrue(phone.isClosed)
    }

    /// The phone refuses correctly signed station messages that come at the wrong time.
    func testPhoneRefusesMessagesAtTheWrongTime() throws {
        let result = ScanResultMessage(accepted: true, message: "Accepted: Main entrance.",
                                       nextChallenge: SecureRandom.bytes(16))
        // A result when no scan was sent.
        var (phone, station) = try phoneOnHandMadeStation()
        XCTAssertEqual(phone.receive(try station.frame(.scanResult(result))), [.close(.unexpectedMessage)])
        // "Approved" on a connection that isn't a pairing.
        (phone, station) = try phoneOnHandMadeStation()
        XCTAssertEqual(phone.receive(try station.frame(.pairingApproved)), [.close(.unexpectedMessage)])
        // A challenge or a result before the supervisor's answer.
        for message in [StationMessage.scanChallenge(SecureRandom.bytes(16)), .scanResult(result)] {
            (phone, station) = try phoneOnHandMadeStation(pairing: true)
            XCTAssertEqual(phone.receive(try station.frame(message)), [.close(.unexpectedMessage)])
        }
        // A second challenge while a scan waits for its result.
        (phone, station) = try phoneOnHandMadeStation()
        XCTAssertEqual(phone.receive(try station.frame(.scanChallenge(SecureRandom.bytes(16)))), [.show(.readyToScan)])
        let scan = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 64))
        XCTAssertEqual(try phone.send(scan).count, 1)
        XCTAssertEqual(phone.receive(try station.frame(.scanChallenge(SecureRandom.bytes(16)))), [.close(.unexpectedMessage)])
    }

    /// Opens connection `id` on `station` for a hand-made phone, and runs the handshake.
    private func handMadePhone(on station: inout StationLink, _ id: ConnectionID,
                               signer: SoftwareSigner) throws -> HandMadePhone {
        var phone = HandMadePhone(stationKey: station.stationPublicKey, signer: signer, now: { [clock] in clock.now })
        XCTAssertEqual(station.connectionOpened(id), [])
        guard case let .send(stationHello, to: _)? = station.received(phone.helloFrame(), on: id).first else {
            throw LinkError.malformedHandshake
        }
        try phone.read(stationHello: stationHello)
        return phone
    }

    /// The station refuses correctly encrypted phone messages that come at the wrong time.
    func testStationRefusesMessagesAtTheWrongTime() throws {
        var guards = PairedGuards()
        let record = try GuardRecord(name: "Guard One", publicKey: guardOne.publicKey)
        try guards.add(record)
        var station = try bareStation(guards: guards)
        let anyScan = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 64))

        // A scan instead of the identity.
        var phone = try handMadePhone(on: &station, 1, signer: guardOne)
        XCTAssertEqual(station.received(try phone.frame(.scan(anyScan)), on: 1), refused(1, .unexpectedMessage))

        // The identity again, once connected.
        phone = try handMadePhone(on: &station, 2, signer: guardOne)
        let identity = try phone.identity()
        XCTAssertEqual(station.received(try phone.frame(identity), on: 2).last, .show(.guardConnected(record)))
        XCTAssertEqual(station.received(try phone.frame(identity), on: 2),
                       [.close(2, .unexpectedMessage), .show(.guardDisconnected(record, .unexpectedMessage))])

        // Anything before the supervisor's answer.
        let guardTwo = SoftwareSigner()
        phone = try handMadePhone(on: &station, 3, signer: guardTwo)
        let code = station.pairingCode()
        let request = station.received(try phone.frame(try phone.identity(name: "Guard Two", pairingSecret: code.secret)),
                                       on: 3)
        guard case let .show(.pairingRequest(requestID, name, _))? = request.last else {
            return XCTFail("no pairing request")
        }
        XCTAssertEqual(requestID, 3)
        XCTAssertEqual(name, "Guard Two")
        XCTAssertEqual(station.received(try phone.frame(.scan(anyScan)), on: 3),
                       [.close(3, .unexpectedMessage), .show(.pairingFailed(3, .unexpectedMessage))])
        XCTAssertEqual(station.guards.all, [record])
    }

    // MARK: Denial of service and the station's other duties

    /// A connection that doesn't finish its handshake within 10 seconds is closed, on both sides.
    func testHandshakeTimesOut() throws {
        var station = try bareStation()
        _ = station.connectionOpened(1)
        _ = station.received(Data([0, 0]), on: 1)
        // A phone that sends its hello, then nothing.
        var slow = try PhoneLink(connectingTo: station.stationPublicKey, guardName: "Guard One", signer: guardOne,
                                 now: { [clock] in clock.now })
        _ = station.connectionOpened(2)
        guard case let .send(hello)? = slow.start().first else {
            return XCTFail("no hello")
        }
        XCTAssertEqual(station.received(hello, on: 2).count, 1)
        clock.advance(by: Handshake.timeout)
        XCTAssertEqual(station.tick(), [])
        clock.advance(by: 1)
        XCTAssertEqual(station.tick(), refused(1, .handshakeTimeout) + refused(2, .handshakeTimeout))
        XCTAssertEqual(station.openConnections, 0)

        // Phone side: the station never answers.
        var phone = try PhoneLink(connectingTo: station.stationPublicKey, guardName: "Guard One", signer: guardOne,
                                  now: { [clock] in clock.now })
        _ = phone.start()
        clock.advance(by: Handshake.timeout)
        XCTAssertEqual(phone.tick(), [])
        clock.advance(by: 1)
        XCTAssertEqual(phone.tick(), [.close(.handshakeTimeout)])
        XCTAssertTrue(phone.isClosed)
    }

    /// The supervisor has 2 minutes to approve. Then the station closes the connection on its own,
    /// and a late Approve is refused. Connected phones are never timed out.
    func testApprovalTimesOut() throws {
        let net = try makeNetwork()
        let connected = try net.pair(guardOne)
        let waiting = net.connect(try net.pairingLink(SoftwareSigner(), name: "Guard Two"))
        clock.advance(by: StationLink.approvalTimeout)
        net.tick()
        XCTAssertNil(net.stationClosed[waiting])
        clock.advance(by: 1)
        net.tick()
        XCTAssertEqual(net.stationClosed[waiting], .approvalTimeout)
        XCTAssertNil(net.stationClosed[connected])
        net.approve(waiting)
        XCTAssertEqual(net.station.guards.all.count, 1)

        let late = net.connect(try net.pairingLink(SoftwareSigner(), name: "Guard Three"))
        clock.advance(by: StationLink.approvalTimeout + 1)
        net.approve(late)
        XCTAssertEqual(net.stationClosed[late], .approvalTimeout)
        XCTAssertEqual(net.station.guards.all.count, 1)
    }

    /// At most 16 connections at once: the 17th is refused at once, and its bytes are ignored.
    func testConnectionLimit() throws {
        var station = try bareStation()
        for id in 1...StationLink.maxConnections {
            XCTAssertEqual(station.connectionOpened(id), [])
        }
        XCTAssertEqual(station.connectionOpened(17), refused(17, .tooManyConnections))
        XCTAssertEqual(station.received(Data([0, 0, 0, 1, 0]), on: 17), [])
        XCTAssertEqual(station.openConnections, StationLink.maxConnections)
        XCTAssertEqual(station.connectionClosed(1), [])
        XCTAssertEqual(station.connectionOpened(18), [])
        // Idle connections are closed after 10 seconds, which frees the places.
        clock.advance(by: Handshake.timeout + 1)
        XCTAssertEqual(station.tick().filter { if case .close = $0 { return true }; return false }.count,
                       StationLink.maxConnections)
        XCTAssertEqual(station.openConnections, 0)
    }

    /// One scan at a time: the phone can't send a second scan before the first one's result.
    func testOneScanAtATime() throws {
        let net = try makeNetwork()
        let entrance = try net.station.checkpoints.add(name: "Main entrance")
        let id = try net.pair(guardOne)
        let oversized = SignedScan(report: Data(repeating: 0x20, count: SignedScan.maxReportSize + 1),
                                   signature: Data(repeating: 1, count: 64))
        let shortSignature = SignedScan(report: Data("{}".utf8), signature: Data(repeating: 1, count: 63))
        for invalid in [oversized, shortSignature] {
            XCTAssertThrowsError(try net.send(invalid, on: id)) { error in
                XCTAssertEqual(error as? PhoneLinkError, .invalidScan)
            }
        }
        let scan = try net.signedScan(on: id, entrance, signer: guardOne, counter: 1)
        try net.send(scan, on: id, deliver: false)
        XCTAssertNil(net.phones[id]?.link.challenge)
        XCTAssertThrowsError(try net.send(scan, on: id, deliver: false)) { error in
            XCTAssertEqual(error as? PhoneLinkError, .notReadyToScan)
        }
        net.deliver()
        XCTAssertEqual(net.lastResult(id)?.accepted, true)
        try net.scan(on: id, entrance, signer: guardOne, counter: 2)
        XCTAssertEqual(net.lastResult(id)?.accepted, true)
    }

    /// One phone, one connection: when a phone connects again, its older connection is closed, and
    /// the older connection's challenge no longer works.
    func testNewConnectionReplacesTheOldOne() throws {
        let net = try makeNetwork()
        let entrance = try net.station.checkpoints.add(name: "Main entrance")
        let old = try net.pair(guardOne)
        let record = try XCTUnwrap(net.station.guards.all.first)
        let stale = try net.signedScan(on: old, entrance, signer: guardOne, counter: 1)
        let new = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.stationClosed[old], .replacedByNewConnection)
        XCTAssertEqual(net.station.connectedGuards, [record])
        XCTAssertEqual(net.station.openConnections, 1)
        try net.send(stale, on: new)
        XCTAssertEqual(net.lastResult(new)?.message, ScanRejection.replacedChallenge.description)
        try net.scan(on: new, entrance, signer: guardOne, counter: 2)
        XCTAssertEqual(net.lastResult(new)?.accepted, true)
    }

    /// Revoking a phone closes its connection at once; it can't reconnect, only pair again.
    func testRevokedPhoneIsDisconnectedAndRefused() throws {
        let net = try makeNetwork()
        let id = try net.pair(guardOne)
        let record = try XCTUnwrap(net.station.guards.all.first)
        let actions = try net.station.revoke(guardID: record.id)
        XCTAssertEqual(actions, [.close(id, .guardRevoked), .show(.guardDisconnected(record, .guardRevoked))])
        net.apply(actions)
        XCTAssertTrue(net.station.guards.all.isEmpty)
        XCTAssertEqual(net.station.openConnections, 0)
        XCTAssertThrowsError(try net.station.revoke(guardID: record.id)) { error in
            XCTAssertEqual(error as? PairedGuardsError, .unknownGuard)
        }
        let again = net.connect(try net.reconnectLink(guardOne))
        XCTAssertEqual(net.stationClosed[again], .unknownPhone)
        let paired = try net.pair(guardOne)
        XCTAssertEqual(net.events(paired).last, .readyToScan)
    }

    // MARK: Small rules

    func testNamesAreChecked() throws {
        XCTAssertThrowsError(try StationLink(stationKey: P256.Signing.PrivateKey(), serviceName: " ")) { error in
            XCTAssertEqual(error as? PairingCodeError, .invalidServiceName)
        }
        let key = P256.Signing.PrivateKey().publicKey
        XCTAssertThrowsError(try PhoneLink(connectingTo: key, guardName: "", signer: guardOne)) { error in
            XCTAssertEqual(error as? PairedGuardsError, .invalidName)
        }
        let code = PairingCode(stationKey: key, serviceName: "QR Rounds station", secret: Data(count: 16),
                               expiresAt: clock.now)
        XCTAssertThrowsError(try PhoneLink(pairingWith: code, guardName: "Guard\u{200B}One", signer: guardOne)) { error in
            XCTAssertEqual(error as? PairedGuardsError, .invalidName)
        }
    }

    /// A closed link stays closed: it ignores everything, and a new connection needs a new link.
    func testClosedLinkStaysClosed() throws {
        var phone = try PhoneLink(connectingTo: P256.Signing.PrivateKey().publicKey, guardName: "Guard One",
                                  signer: guardOne, now: { [clock] in clock.now })
        XCTAssertEqual(phone.receive(Frame.encode(Data([1]))), [.close(.unexpectedMessage)])
        XCTAssertTrue(phone.isClosed)
        XCTAssertEqual(phone.start(), [])
        XCTAssertEqual(phone.receive(Frame.encode(Data([1]))), [])
        clock.advance(by: 60)
        XCTAssertEqual(phone.tick(), [])

        var started = try PhoneLink(connectingTo: P256.Signing.PrivateKey().publicKey, guardName: "Guard One",
                                    signer: guardOne, now: { [clock] in clock.now })
        XCTAssertEqual(started.start().count, 1)
        XCTAssertEqual(started.start(), [])
    }

    func testEveryLinkErrorHasItsOwnSentence() {
        let sentences = LinkError.allCases.map(\.description)
        XCTAssertEqual(Set(sentences).count, LinkError.allCases.count)
        XCTAssertTrue(sentences.allSatisfy { !$0.isEmpty && $0.hasSuffix(".") })
        XCTAssertNotEqual(PhoneLinkError.notReadyToScan.description, PhoneLinkError.invalidScan.description)
    }
}
