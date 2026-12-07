import Foundation
import CryptoKit
@testable import QRRoundsCore

struct DiskFull: Error {}

/// The phone's Keychain, in memory. It can be made to fail, and it records the order of the saves.
final class MemoryGuardStore: GuardStore {
    var pairing: GuardPairing?
    var counter: UInt64?
    var failPairing = false
    var failCounter = false
    /// Called at each save, before it is recorded: lets a test look at the world at that moment.
    var onSave: ((String) -> Void)?

    func savePairing(_ pairing: GuardPairing) throws {
        onSave?("pairing")
        if failPairing {
            throw DiskFull()
        }
        self.pairing = pairing
    }

    func saveCounter(_ counter: UInt64) throws {
        onSave?("counter \(counter)")
        if failCounter {
            throw DiskFull()
        }
        self.counter = counter
    }
}

/// A guard key that counts its signatures, and can fail like a cancelled Face ID.
final class FaceIDSigner: ScanSigner {
    private let key = P256.Signing.PrivateKey()
    var cancels = false
    /// Called at each signature, before it is made: lets a test make Face ID slow.
    var onSign: (() -> Void)?
    private(set) var signatures = 0

    var publicKey: P256.Signing.PublicKey {
        key.publicKey
    }

    func signature(for data: Data) throws -> Data {
        onSign?()
        if cancels {
            throw DiskFull()
        }
        signatures += 1
        return try key.signature(for: data).rawRepresentation
    }
}

/// A guard's phone (`GuardController`) and a station (`StationController`) on one in-memory network.
/// The network finds a station by its Bonjour name; `strangers` are other Macs on the same network.
/// Bytes wait in a queue until `deliver()`.
final class GuardWorld {
    let clock: TestClock
    let stationKey: P256.Signing.PrivateKey
    var station: StationController
    var phone: GuardController
    let store: MemoryGuardStore
    let signer: FaceIDSigner
    /// Other stations on the network, by name (a fake Mac can advertise any name).
    var strangers: [String: StationController] = [:]
    /// The station the phone's connection reached, and the connection's number there.
    private(set) var connection: (station: String, id: ConnectionID)?
    /// When false, `connect` finds nothing (the station is off, or out of reach).
    var stationReachable = true
    /// When true, a connection never opens and never fails (Bonjour still looking).
    var connectionHangs = false
    /// When true, frames to the phone are lost.
    var dropToPhone = false
    /// When true, frames to the station wait (they are still lost if the connection closes).
    var holdToStation = false
    private(set) var positionRequests = 0
    private var toStation: [Data] = []
    private var toPhone: [Data] = []
    private var nextID: ConnectionID = 1

    init(clock: TestClock = TestClock(Date(timeIntervalSince1970: 1_800_000_000)), pairing: GuardPairing? = nil,
         counter: UInt64 = 0) throws {
        self.clock = clock
        stationKey = P256.Signing.PrivateKey()
        station = try StationController(stationKey: stationKey, serviceName: "QR Rounds station", now: { clock.now })
        store = MemoryGuardStore()
        signer = FaceIDSigner()
        phone = GuardController(signer: signer, store: store, pairing: pairing, counter: counter, now: { clock.now })
    }

    // MARK: Driving the phone

    func run(_ commands: [GuardCommand]) {
        for command in commands {
            switch command {
            case let .connect(serviceName):
                open(serviceName)
            case let .send(bytes):
                toStation.append(bytes)
            case .disconnect:
                if let current = connection {
                    connection = nil
                    toStation.removeAll()
                    toPhone.removeAll()
                    withStation(current.station) { $0.connectionClosed(current.id) }
                }
            case .readPosition:
                positionRequests += 1
            }
        }
    }

    /// Calls the phone, runs what it returns, and delivers everything.
    func phoneDoes(_ call: (inout GuardController) -> [GuardCommand]) {
        run(call(&phone))
        deliver()
    }

    func deliver() {
        while let current = connection {
            if !toStation.isEmpty, !holdToStation {
                let bytes = toStation.removeFirst()
                withStation(current.station) { $0.received(bytes, on: current.id) }
            } else if !toPhone.isEmpty {
                let bytes = toPhone.removeFirst()
                if !dropToPhone {
                    run(phone.received(bytes))
                }
            } else {
                return
            }
        }
    }

    func tick() {
        withStation("QR Rounds station") { $0.tick() }
        run(phone.tick())
        deliver()
    }

    // MARK: The network

    private func open(_ serviceName: String) {
        if connectionHangs {
            return
        }
        guard stationReachable, serviceName == "QR Rounds station" || strangers[serviceName] != nil else {
            // Nothing answers: the app's connection fails.
            run(phone.connectionClosed())
            return
        }
        let id = nextID
        nextID += 1
        connection = (station: strangers[serviceName] != nil ? serviceName : "QR Rounds station", id: id)
        withStation(connection?.station ?? "") { $0.connectionOpened(id) }
        if connection != nil {
            run(phone.connectionReady())
        }
    }

    /// Runs a station call and its network commands. A close from the station reaches the phone as
    /// the end of its connection.
    private func withStation(_ name: String,
                             _ call: (inout StationController) throws -> [NetworkCommand]) rethrows {
        let commands: [NetworkCommand]
        if var stranger = strangers[name] {
            commands = try call(&stranger)
            strangers[name] = stranger
        } else {
            commands = try call(&station)
        }
        for command in commands {
            switch command {
            case let .send(bytes, to: id):
                if connection?.id == id {
                    toPhone.append(bytes)
                }
            case let .close(id):
                if connection?.id == id {
                    // What was already sent arrives first, then the end of the connection.
                    deliverToPhoneOnly()
                    connection = nil
                    toStation.removeAll()
                    run(phone.connectionClosed())
                }
            }
        }
    }

    private func deliverToPhoneOnly() {
        while !toPhone.isEmpty, connection != nil {
            let bytes = toPhone.removeFirst()
            if !dropToPhone {
                run(phone.received(bytes))
            }
        }
    }

    /// The network drops the connection on both sides.
    func cut() {
        guard let current = connection else {
            return
        }
        connection = nil
        toStation.removeAll()
        toPhone.removeAll()
        withStation(current.station) { $0.connectionClosed(current.id) }
        run(phone.connectionClosed())
    }

    // MARK: The supervisor

    func pairingCodeText() -> String {
        station.pairingCode().text
    }

    func approve() {
        for pending in station.pendingPairings {
            withStation("QR Rounds station") { $0.approvePairing(on: pending.id) }
        }
        deliver()
    }

    func reject() {
        for pending in station.pendingPairings {
            withStation("QR Rounds station") { $0.rejectPairing(on: pending.id) }
        }
        deliver()
    }

    /// The supervisor revokes every paired phone: the station closes their connections.
    func revokeAll() throws {
        for record in station.guards {
            try withStation("QR Rounds station") { try $0.revokeGuard(id: record.id) }
        }
        deliver()
    }

    /// Pairs the phone with the station, approved by the supervisor.
    func pair(name: String = "Guard One") throws {
        let text = pairingCodeText()
        run(try phone.startPairing(code: text, guardName: name))
        deliver()
        approve()
    }

    func checkpointCode(_ id: String) throws -> String {
        try station.checkpointCode(id: id)
    }

    /// The last accepted or refused scan the station logged.
    var lastStationScan: LogEvent? {
        station.log.entries.last { entry in
            switch entry.event {
            case .scanAccepted, .scanRefused:
                return true
            default:
                return false
            }
        }?.event
    }
}
