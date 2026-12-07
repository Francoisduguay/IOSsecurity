import Foundation
import CryptoKit
@testable import QRRoundsCore

/// What the station returns when it refuses a connection before any guard is identified on it.
func refused(_ id: ConnectionID, _ reason: LinkError) -> [StationAction] {
    [.close(id, reason), .show(.connectionRefused(id, reason))]
}

/// One phone's end of a test connection.
struct TestPhone {
    var link: PhoneLink
    var events: [PhoneEvent] = []
    /// Why the phone closed the connection, if it did.
    var closed: LinkError?
}

/// A station and its phones, connected in memory. Frames wait in a queue until `deliver()`.
/// `intercept` sees every frame on the way and can change it or drop it (a man-in-the-middle).
final class TestNetwork {
    struct Packet {
        let toStation: Bool
        let connection: ConnectionID
        let bytes: Data
    }

    let clock: TestClock
    let stationKey: P256.Signing.PrivateKey
    var station: StationLink
    private(set) var stationEvents: [StationEvent] = []
    /// Why the station closed each connection it closed.
    private(set) var stationClosed: [ConnectionID: LinkError] = [:]
    private(set) var phones: [ConnectionID: TestPhone] = [:]
    /// Every frame put on the wire, in order (before `intercept`).
    private(set) var packets: [Packet] = []
    /// Returns the bytes to deliver (changed or not), or nil to drop the frame.
    var intercept: ((Packet) -> Data?)?
    /// Delivers every frame one byte at a time.
    var byteByByte = false
    private var queue: [Packet] = []
    private var nextID: ConnectionID = 1

    init(clock: TestClock, stationKey: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) throws {
        self.clock = clock
        self.stationKey = stationKey
        station = try StationLink(stationKey: stationKey, serviceName: "QR Rounds station", now: { clock.now })
    }

    // MARK: Network

    /// Opens a connection for `link`, starts its handshake and delivers everything.
    @discardableResult
    func connect(_ link: PhoneLink) -> ConnectionID {
        let id = nextID
        nextID += 1
        phones[id] = TestPhone(link: link)
        apply(station.connectionOpened(id))
        if stationClosed[id] == nil {
            apply(phones[id]?.link.start() ?? [], phone: id)
        }
        deliver()
        return id
    }

    /// Puts raw bytes on the wire, as an attacker would, and delivers.
    func inject(_ bytes: Data, toStation: Bool, on id: ConnectionID) {
        queue.append(Packet(toStation: toStation, connection: id, bytes: bytes))
        deliver()
    }

    /// Delivers the frames waiting, and the answers they cause, until nothing is left.
    func deliver() {
        while !queue.isEmpty {
            let packet = queue.removeFirst()
            packets.append(packet)
            let bytes: Data?
            if let intercept {
                bytes = intercept(packet)
            } else {
                bytes = packet.bytes
            }
            guard let bytes else {
                continue
            }
            // The network may cut a frame anywhere: with `byteByByte`, every byte arrives alone.
            for chunk in byteByByte ? bytes.map({ Data([$0]) }) : [bytes] {
                if packet.toStation {
                    apply(station.received(chunk, on: packet.connection))
                } else {
                    apply(phones[packet.connection]?.link.receive(chunk) ?? [], phone: packet.connection)
                }
            }
        }
    }

    /// The network connection ends (the phone walked away): the station is told, not the phone.
    func disconnect(_ id: ConnectionID) {
        apply(station.connectionClosed(id))
    }

    func apply(_ actions: [StationAction]) {
        for action in actions {
            switch action {
            case let .send(bytes, to: id):
                queue.append(Packet(toStation: false, connection: id, bytes: bytes))
            case let .show(event):
                stationEvents.append(event)
            case let .close(id, reason):
                stationClosed[id] = reason
            }
        }
    }

    func apply(_ actions: [PhoneAction], phone id: ConnectionID) {
        for action in actions {
            switch action {
            case let .send(bytes):
                queue.append(Packet(toStation: true, connection: id, bytes: bytes))
            case let .show(event):
                phones[id]?.events.append(event)
            case let .close(reason):
                phones[id]?.closed = reason
                // The phone app closes the network connection: the station sees it end.
                apply(station.connectionClosed(id))
            }
        }
    }

    /// Both sides' timers.
    func tick() {
        apply(station.tick())
        for id in phones.keys.sorted() {
            apply(phones[id]?.link.tick() ?? [], phone: id)
        }
        deliver()
    }

    // MARK: Phones and the supervisor

    func events(_ id: ConnectionID) -> [PhoneEvent] {
        phones[id]?.events ?? []
    }

    /// The comparison code shown on the phone, if any.
    func comparisonCode(_ id: ConnectionID) -> String? {
        for case let .comparisonCode(code) in events(id) {
            return code
        }
        return nil
    }

    /// The station's current pairing code, as a phone reads it from the QR code.
    func scannedPairingCode() throws -> PairingCode {
        try PairingCode.parse(station.pairingCode().text, now: clock.now)
    }

    func pairingLink(_ signer: any ScanSigner, name: String = "Guard One") throws -> PhoneLink {
        try PhoneLink(pairingWith: try scannedPairingCode(), guardName: name, signer: signer, now: { [clock] in clock.now })
    }

    func reconnectLink(_ signer: any ScanSigner, name: String = "Guard One") throws -> PhoneLink {
        try PhoneLink(connectingTo: station.stationPublicKey, guardName: name, signer: signer, now: { [clock] in clock.now })
    }

    func approve(_ id: ConnectionID) {
        apply(station.approvePairing(on: id))
        deliver()
    }

    func reject(_ id: ConnectionID) {
        apply(station.rejectPairing(on: id))
        deliver()
    }

    /// Pairs a phone and approves it: returns its connection, ready to scan.
    func pair(_ signer: any ScanSigner, name: String = "Guard One") throws -> ConnectionID {
        let id = connect(try pairingLink(signer, name: name))
        approve(id)
        return id
    }

    /// The phone on `id` scans `checkpoint`'s current code with the challenge it holds, and signs.
    /// Throws `PhoneLinkError.notReadyToScan` if the phone has no challenge.
    func signedScan(on id: ConnectionID, _ checkpoint: Checkpoint, signer: any ScanSigner, counter: UInt64,
                    at location: GeoFix? = nil) throws -> SignedScan {
        guard let challenge = phones[id]?.link.challenge else {
            throw PhoneLinkError.notReadyToScan
        }
        let code = try station.checkpoints.code(for: checkpoint.id, signingKey: stationKey)
        let draft = try ScanDraft.make(checkpointCode: code, stationKey: stationKey.publicKey, challenge: challenge,
                                       location: location, counter: counter, now: clock.now)
        return try draft.signed(with: signer)
    }

    /// The phone on `id` sends `scan` (and, unless `deliver` is false, gets the answer).
    func send(_ scan: SignedScan, on id: ConnectionID, deliver: Bool = true) throws {
        apply(try phones[id]?.link.send(scan) ?? [], phone: id)
        if deliver {
            self.deliver()
        }
    }

    /// Scans, signs, sends and gets the answer.
    func scan(on id: ConnectionID, _ checkpoint: Checkpoint, signer: any ScanSigner, counter: UInt64,
              at location: GeoFix? = nil) throws {
        try send(try signedScan(on: id, checkpoint, signer: signer, counter: counter, at: location), on: id)
    }

    /// The pairing requests the supervisor saw.
    var pairingRequests: [(id: ConnectionID, name: String, code: String)] {
        stationEvents.compactMap { event -> (id: ConnectionID, name: String, code: String)? in
            guard case let .pairingRequest(id, name, code) = event else { return nil }
            return (id, name, code)
        }
    }

    /// The frames sent on connection `id` in one direction, in order (before `intercept`).
    func frames(on id: ConnectionID, toStation: Bool) -> [Data] {
        packets.filter { $0.connection == id && $0.toStation == toStation }.map(\.bytes)
    }

    /// The last scan result the phone on `id` received.
    func lastResult(_ id: ConnectionID) -> ScanResultMessage? {
        for case let .scanResult(result) in events(id).reversed() {
            return result
        }
        return nil
    }
}

/// A hacked phone that signs a handshake with a signature recorded from an earlier connection
/// (so over an old transcript, with an old challenge).
final class ReplayingSigner: ScanSigner {
    private let real: SoftwareSigner
    private var recorded: [Data] = []
    var replay = false

    init(_ real: SoftwareSigner) {
        self.real = real
    }

    var publicKey: P256.Signing.PublicKey {
        real.publicKey
    }

    func signature(for data: Data) throws -> Data {
        if replay, let old = recorded.first {
            return old
        }
        let signature = try real.signature(for: data)
        recorded.append(signature)
        return signature
    }
}

/// The guard cancels Face ID.
struct CancellingSigner: ScanSigner {
    struct Cancelled: Error {}

    let publicKey = P256.Signing.PrivateKey().publicKey

    func signature(for data: Data) throws -> Data {
        throw Cancelled()
    }
}

/// Counts the signatures asked: in the app, each one is a Face ID prompt.
final class CountingSigner: ScanSigner {
    private let real = SoftwareSigner()
    private(set) var count = 0

    var publicKey: P256.Signing.PublicKey {
        real.publicKey
    }

    func signature(for data: Data) throws -> Data {
        count += 1
        return try real.signature(for: data)
    }
}

/// An attacker's phone that claims another guard's public key, but only has its own private key.
struct ImpostorSigner: ScanSigner {
    let publicKey: P256.Signing.PublicKey
    private let ownKey = P256.Signing.PrivateKey()

    init(claiming victim: P256.Signing.PublicKey) {
        publicKey = victim
    }

    func signature(for data: Data) throws -> Data {
        try ownKey.signature(for: data).rawRepresentation
    }
}

/// A station written by hand with the internal pieces, to send what `StationLink` never sends:
/// messages signed with another key, or at the wrong time.
struct HandMadeStation {
    let key: P256.Signing.PrivateKey
    let now: () -> Date
    private(set) var channel: SecureChannel?

    init(key: P256.Signing.PrivateKey, now: @escaping () -> Date) {
        self.key = key
        self.now = now
    }

    /// Handshake, station side, done right: returns the StationHello frame for the phone's hello frame.
    mutating func answer(_ helloFrame: Data) throws -> Data {
        var decoder = FrameDecoder()
        guard let bytes = try decoder.append(helloFrame).first else {
            throw LinkError.malformedMessage
        }
        let hello = try Hello.parse(bytes, now: now())
        let ephemeralKey = P256.KeyAgreement.PrivateKey()
        let body = HelloFields.encode(type: HelloFields.stationHelloType, ephemeralKey: ephemeralKey.publicKey,
                                      random: SecureRandom.bytes(Handshake.randomSize), now: now())
        let transcript = Handshake.transcriptHash(stationKey: key.publicKey, hello: hello.bytes, stationHelloBody: body)
        let signature = try key.signature(for: Handshake.stationSigningInput(transcript))
        let secrets = try Handshake.sessionSecrets(ourKey: ephemeralKey, theirKey: hello.fields.ephemeralKey,
                                                   transcript: transcript)
        channel = SecureChannel(transcript: transcript, sendKey: secrets.stationToPhone,
                                receiveKey: secrets.phoneToStation)
        return Frame.encode(body + signature.rawRepresentation)
    }

    /// `message` as the next frame of the channel, signed with `signingKey` (the station's key by default).
    mutating func frame(_ message: StationMessage, signedWith signingKey: P256.Signing.PrivateKey? = nil) throws -> Data {
        guard var channel else {
            throw LinkError.unexpectedMessage
        }
        let plaintext = try message.plaintext(number: channel.nextSendNumber, transcript: channel.transcript,
                                              stationKey: signingKey ?? key, now: now())
        let frame = Frame.encode(try channel.seal(plaintext))
        self.channel = channel
        return frame
    }
}

/// A phone written by hand with the internal pieces (a hacked phone): after a correct handshake,
/// it sends whatever it wants in the channel.
struct HandMadePhone {
    let stationKey: P256.Signing.PublicKey
    let signer: SoftwareSigner
    let now: () -> Date
    private let ephemeralKey = P256.KeyAgreement.PrivateKey()
    private var hello = Data()
    private(set) var channel: SecureChannel?

    init(stationKey: P256.Signing.PublicKey, signer: SoftwareSigner, now: @escaping () -> Date) {
        self.stationKey = stationKey
        self.signer = signer
        self.now = now
    }

    mutating func helloFrame() -> Data {
        hello = HelloFields.encode(type: HelloFields.helloType, ephemeralKey: ephemeralKey.publicKey,
                                   random: SecureRandom.bytes(Handshake.randomSize), now: now())
        return Frame.encode(hello)
    }

    /// Reads the StationHello frame (checking the station's signature) and sets up the channel.
    mutating func read(stationHello frame: Data) throws {
        var decoder = FrameDecoder()
        guard let bytes = try decoder.append(frame).first else {
            throw LinkError.malformedMessage
        }
        let stationHello = try StationHello.parse(bytes, now: now())
        let transcript = Handshake.transcriptHash(stationKey: stationKey, hello: hello, stationHelloBody: stationHello.body)
        guard stationKey.isValidSignature(stationHello.signature, for: Handshake.stationSigningInput(transcript)) else {
            throw LinkError.badStationSignature
        }
        let secrets = try Handshake.sessionSecrets(ourKey: ephemeralKey, theirKey: stationHello.fields.ephemeralKey,
                                                   transcript: transcript)
        channel = SecureChannel(transcript: transcript, sendKey: secrets.phoneToStation,
                                receiveKey: secrets.stationToPhone)
    }

    /// A correct identity message: the guard's signature over this connection's transcript, and a
    /// pairing proof if `pairingSecret` is given.
    func identity(name: String = "Guard One", pairingSecret: Data? = nil) throws -> PhoneMessage {
        guard let channel else {
            throw LinkError.unexpectedMessage
        }
        let signature = try P256.Signing.ECDSASignature(
            rawRepresentation: try signer.signature(for: Handshake.guardSigningInput(channel.transcript)))
        let proof = pairingSecret.map {
            PairingProof.make(secret: $0, transcript: channel.transcript, guardKey: signer.publicKey.x963Representation)
        }
        return .identity(GuardIdentity(name: name, guardKey: signer.publicKey, signature: signature, pairingProof: proof))
    }

    /// `message` as the next frame of the channel.
    mutating func frame(_ message: PhoneMessage) throws -> Data {
        guard var channel else {
            throw LinkError.unexpectedMessage
        }
        let frame = Frame.encode(try channel.seal(try message.plaintext()))
        self.channel = channel
        return frame
    }
}
