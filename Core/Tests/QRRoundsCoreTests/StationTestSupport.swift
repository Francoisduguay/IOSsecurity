import Foundation
import CryptoKit
@testable import QRRoundsCore

/// The station as the Mac app drives it, without its screens: a `StationController`, and phones
/// connected in memory. Frames wait in a queue until `deliver()`.
final class TestStationApp {
    let clock: TestClock
    let stationKey: P256.Signing.PrivateKey
    var controller: StationController
    private(set) var phones: [ConnectionID: TestPhone] = [:]
    /// The connections the station closed.
    private(set) var closedByStation: Set<ConnectionID> = []
    private var queue: [(toStation: Bool, id: ConnectionID, bytes: Data)] = []
    private var nextID: ConnectionID = 1

    init(clock: TestClock, stationKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey(),
         backup: StationBackup? = nil) throws {
        self.clock = clock
        self.stationKey = stationKey
        controller = try StationController(stationKey: stationKey, serviceName: "QR Rounds station", backup: backup,
                                           now: { clock.now })
    }

    /// The log's events, in order.
    var events: [LogEvent] {
        controller.log.entries.map(\.event)
    }

    // MARK: Network

    /// Opens a connection for `link`, starts its handshake and delivers everything.
    @discardableResult
    func connect(_ link: PhoneLink) -> ConnectionID {
        let id = openRaw()
        phones[id] = TestPhone(link: link)
        if !closedByStation.contains(id) {
            apply(phones[id]?.link.start() ?? [], phone: id)
        }
        deliver()
        return id
    }

    /// Opens a connection with no phone behind it (an attacker writes on it with `inject`).
    func openRaw() -> ConnectionID {
        let id = nextID
        nextID += 1
        apply(controller.connectionOpened(id))
        return id
    }

    func inject(_ bytes: Data, on id: ConnectionID) {
        queue.append((toStation: true, id: id, bytes: bytes))
        deliver()
    }

    func deliver() {
        while !queue.isEmpty {
            let packet = queue.removeFirst()
            if packet.toStation {
                apply(controller.received(packet.bytes, on: packet.id))
            } else {
                apply(phones[packet.id]?.link.receive(packet.bytes) ?? [], phone: packet.id)
            }
        }
    }

    /// The phone walks away: the station sees the connection end.
    func disconnect(_ id: ConnectionID) {
        apply(controller.connectionClosed(id))
    }

    func apply(_ commands: [NetworkCommand]) {
        for command in commands {
            switch command {
            case let .send(bytes, to: id):
                queue.append((toStation: false, id: id, bytes: bytes))
            case let .close(id):
                closedByStation.insert(id)
            }
        }
    }

    func apply(_ actions: [PhoneAction], phone id: ConnectionID) {
        for action in actions {
            switch action {
            case let .send(bytes):
                queue.append((toStation: true, id: id, bytes: bytes))
            case let .show(event):
                phones[id]?.events.append(event)
            case let .close(reason):
                phones[id]?.closed = reason
                apply(controller.connectionClosed(id))
            }
        }
    }

    func tick() {
        apply(controller.tick())
        deliver()
    }

    // MARK: Phones and the supervisor

    func comparisonCode(_ id: ConnectionID) -> String? {
        for case let .comparisonCode(code) in phones[id]?.events ?? [] {
            return code
        }
        return nil
    }

    func pairingLink(_ signer: any ScanSigner, name: String = "Guard One") throws -> PhoneLink {
        let code = try PairingCode.parse(controller.pairingCode().text, now: clock.now)
        return try PhoneLink(pairingWith: code, guardName: name, signer: signer, now: { [clock] in clock.now })
    }

    func reconnectLink(_ signer: any ScanSigner, name: String = "Guard One") throws -> PhoneLink {
        try PhoneLink(connectingTo: stationKey.publicKey, guardName: name, signer: signer,
                      now: { [clock] in clock.now })
    }

    func approve(_ id: ConnectionID) {
        apply(controller.approvePairing(on: id))
        deliver()
    }

    func reject(_ id: ConnectionID) {
        apply(controller.rejectPairing(on: id))
        deliver()
    }

    /// Pairs a phone and approves it: returns its connection, ready to scan.
    func pair(_ signer: any ScanSigner, name: String = "Guard One") throws -> ConnectionID {
        let id = connect(try pairingLink(signer, name: name))
        approve(id)
        return id
    }

    /// The phone on `id` scans `code` with the challenge it holds, signs and sends it, and gets the answer.
    func scan(on id: ConnectionID, code: String, signer: any ScanSigner, counter: UInt64,
              at location: GeoFix? = nil) throws {
        guard let challenge = phones[id]?.link.challenge else {
            throw PhoneLinkError.notReadyToScan
        }
        let draft = try ScanDraft.make(checkpointCode: code, stationKey: stationKey.publicKey, challenge: challenge,
                                       location: location, counter: counter, now: clock.now)
        apply(try phones[id]?.link.send(try draft.signed(with: signer)) ?? [], phone: id)
        deliver()
    }

    /// Same, with the checkpoint's current code.
    func scan(on id: ConnectionID, _ checkpointID: String, signer: any ScanSigner, counter: UInt64,
              at location: GeoFix? = nil) throws {
        try scan(on: id, code: try controller.checkpointCode(id: checkpointID), signer: signer, counter: counter,
                 at: location)
    }

    func lastResult(_ id: ConnectionID) -> ScanResultMessage? {
        for case let .scanResult(result) in (phones[id]?.events ?? []).reversed() {
            return result
        }
        return nil
    }

    /// The accepted scans in the log.
    var scanRecords: [ScanRecord] {
        events.compactMap { event -> ScanRecord? in
            if case let .scanAccepted(record) = event { return record }
            return nil
        }
    }
}

extension GuardRef {
    init(_ signer: any ScanSigner, name: String) {
        self.init(name: name, id: signer.publicKey.x963Representation)
    }
}
