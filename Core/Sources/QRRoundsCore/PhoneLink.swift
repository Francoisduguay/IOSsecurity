import Foundation
import CryptoKit

/// What the phone app must do after calling `PhoneLink`.
public enum PhoneAction: Equatable {
    /// Write these bytes to the connection (one complete frame).
    case send(Data)
    /// Show this to the guard.
    case show(PhoneEvent)
    /// Close the connection and show the reason. The link is finished: make a new one to reconnect.
    case close(LinkError)
}

public enum PhoneEvent: Equatable {
    /// First pairing: show this 6-digit code. The supervisor checks it is the same on the station.
    case comparisonCode(String)
    /// The supervisor approved the pairing: keep the station's key and Bonjour name for next time.
    case paired
    /// The station sent a challenge: the guard can scan (`PhoneLink.challenge`).
    case readyToScan
    /// The station's answer to the last scan. The next challenge is already in `PhoneLink.challenge`.
    case scanResult(ScanResultMessage)
}

/// Phone side of ONE connection to the station: a state machine with no networking. The app gives
/// it the bytes it receives, and does what it returns (send, show, close).
///
/// It runs the handshake (see `Handshake`) with the station key pinned from the pairing QR code,
/// then the encrypted channel. Any error closes the connection: a new connection means a new
/// handshake, with new keys.
public struct PhoneLink {
    /// The station's long-term public key, from the pairing QR code. Only this key is trusted.
    public let stationKey: P256.Signing.PublicKey
    /// The station's challenge for the next scan, to pass to `ScanDraft.make`. Nil when there is
    /// none yet, or while a scan waits for its result: one scan at a time.
    public private(set) var challenge: Data?

    private let guardName: String
    private let signer: any ScanSigner
    /// The pairing code's secret for a first pairing; nil to reconnect.
    private let pairingSecret: Data?
    private let pairingExpiresAt: Date?
    private let now: () -> Date
    private var frames = FrameDecoder()
    private var state = State.notStarted

    private enum State {
        case notStarted
        /// Holds the ephemeral private key until the station's hello arrives, and no longer.
        case awaitingStationHello(ephemeralKey: P256.KeyAgreement.PrivateKey, hello: Data, startedAt: Date)
        case awaitingApproval(SecureChannel)
        case connected(SecureChannel, scanInFlight: Bool)
        case closed
    }

    /// A first pairing, with a scanned pairing code. Throws if the guard's name breaks the name rules.
    public init(pairingWith code: PairingCode, guardName: String, signer: any ScanSigner,
                now: @escaping () -> Date = Date.init) throws {
        try GuardRecord.validateName(guardName)
        stationKey = code.stationKey
        pairingSecret = code.secret
        pairingExpiresAt = code.expiresAt
        self.guardName = guardName
        self.signer = signer
        self.now = now
    }

    /// A connection to the station this phone is already paired with.
    public init(connectingTo stationKey: P256.Signing.PublicKey, guardName: String, signer: any ScanSigner,
                now: @escaping () -> Date = Date.init) throws {
        try GuardRecord.validateName(guardName)
        self.stationKey = stationKey
        pairingSecret = nil
        pairingExpiresAt = nil
        self.guardName = guardName
        self.signer = signer
        self.now = now
    }

    public var isClosed: Bool {
        if case .closed = state { return true }
        return false
    }

    /// True once the station's hello passed its checks and the guard's signed identity was sent,
    /// until the link fails. If the station closes the connection after that and before any
    /// challenge, it refused this phone (revoked, or never approved).
    public var identitySent: Bool {
        switch state {
        case .awaitingApproval, .connected:
            return true
        case .notStarted, .awaitingStationHello, .closed:
            return false
        }
    }

    /// Starts the handshake: returns the Hello to send.
    public mutating func start() -> [PhoneAction] {
        guard case .notStarted = state else {
            return []
        }
        let time = now()
        if let expiry = pairingExpiresAt, time > expiry {
            return fail(LinkError.pairingCodeExpired)
        }
        let ephemeralKey = P256.KeyAgreement.PrivateKey()
        let hello = HelloFields.encode(type: HelloFields.helloType, ephemeralKey: ephemeralKey.publicKey,
                                       random: SecureRandom.bytes(Handshake.randomSize), now: time)
        state = .awaitingStationHello(ephemeralKey: ephemeralKey, hello: hello, startedAt: time)
        return [.send(Frame.encode(hello))]
    }

    /// Bytes received from the station.
    public mutating func receive(_ bytes: Data) -> [PhoneAction] {
        guard !isClosed else {
            return []
        }
        let received: [Data]
        do {
            received = try frames.append(bytes)
        } catch {
            return fail(error)
        }
        var actions: [PhoneAction] = []
        for frame in received where !isClosed {
            do {
                actions += try handle(frame)
            } catch {
                actions += fail(error)
            }
        }
        return actions
    }

    /// Sends a signed scan. It must answer `challenge`: build it with `ScanDraft.make(challenge: ...)`.
    /// Throws `PhoneLinkError` if the link isn't ready (no challenge yet, or a scan waiting for its result).
    public mutating func send(_ scan: SignedScan) throws -> [PhoneAction] {
        guard case .connected(var channel, scanInFlight: false) = state, challenge != nil else {
            throw PhoneLinkError.notReadyToScan
        }
        guard scan.report.count <= SignedScan.maxReportSize, scan.signature.count == Handshake.signatureSize else {
            throw PhoneLinkError.invalidScan
        }
        let frame: Data
        do {
            frame = Frame.encode(try channel.seal(try PhoneMessage.scan(scan).plaintext()))
        } catch {
            return fail(error)
        }
        // The challenge is used up: the next one comes with the result.
        challenge = nil
        state = .connected(channel, scanInFlight: true)
        return [.send(frame)]
    }

    /// Call it every second or so: closes a handshake that takes more than 10 seconds.
    public mutating func tick() -> [PhoneAction] {
        if case let .awaitingStationHello(_, _, startedAt) = state,
           now().timeIntervalSince(startedAt) > Handshake.timeout {
            return fail(LinkError.handshakeTimeout)
        }
        return []
    }

    private mutating func handle(_ frame: Data) throws -> [PhoneAction] {
        switch state {
        case .notStarted, .closed:
            throw LinkError.unexpectedMessage
        case let .awaitingStationHello(ephemeralKey, hello, _):
            return try handleStationHello(frame, ephemeralKey: ephemeralKey, hello: hello)
        case .awaitingApproval(var channel):
            switch try readStationMessage(frame, &channel) {
            case .pairingApproved:
                state = .connected(channel, scanInFlight: false)
                return [.show(.paired)]
            case .pairingRejected:
                throw LinkError.pairingRejected
            case .scanChallenge, .scanResult:
                throw LinkError.unexpectedMessage
            }
        case .connected(var channel, let scanInFlight):
            switch try readStationMessage(frame, &channel) {
            case .scanChallenge(let value) where !scanInFlight:
                challenge = value
                state = .connected(channel, scanInFlight: false)
                return [.show(.readyToScan)]
            case .scanResult(let result) where scanInFlight:
                challenge = result.nextChallenge
                state = .connected(channel, scanInFlight: false)
                return [.show(.scanResult(result))]
            default:
                throw LinkError.unexpectedMessage
            }
        }
    }

    /// Handshake steps 2 to 4, phone side.
    private mutating func handleStationHello(_ frame: Data, ephemeralKey: P256.KeyAgreement.PrivateKey,
                                             hello: Data) throws -> [PhoneAction] {
        let stationHello = try StationHello.parse(frame, now: now())
        let transcript = Handshake.transcriptHash(stationKey: stationKey, hello: hello, stationHelloBody: stationHello.body)
        // Only the key pinned at pairing can make this signature: a fake Mac, or a man-in-the-middle
        // that swapped an ephemeral key, is caught here.
        guard stationKey.isValidSignature(stationHello.signature, for: Handshake.stationSigningInput(transcript)) else {
            throw LinkError.badStationSignature
        }
        let secrets = try Handshake.sessionSecrets(ourKey: ephemeralKey, theirKey: stationHello.fields.ephemeralKey,
                                                   transcript: transcript)
        var channel = SecureChannel(transcript: transcript, sendKey: secrets.phoneToStation,
                                    receiveKey: secrets.stationToPhone)
        // The guard signs the transcript, which holds the station's fresh challenge (slide 18). In the
        // app this is the Secure Enclave key, and Face ID is asked here.
        let signature: P256.Signing.ECDSASignature
        do {
            signature = try P256.Signing.ECDSASignature(
                rawRepresentation: try signer.signature(for: Handshake.guardSigningInput(transcript)))
        } catch {
            throw LinkError.guardSigningFailed
        }
        let guardKey = signer.publicKey
        let proof = pairingSecret.map {
            PairingProof.make(secret: $0, transcript: transcript, guardKey: guardKey.x963Representation)
        }
        let identity = GuardIdentity(name: guardName, guardKey: guardKey, signature: signature, pairingProof: proof)
        let frame = Frame.encode(try channel.seal(try PhoneMessage.identity(identity).plaintext()))
        // The ephemeral private key is dropped here: the new state doesn't hold it.
        if pairingSecret != nil {
            state = .awaitingApproval(channel)
            return [.send(frame), .show(.comparisonCode(secrets.comparisonCode))]
        }
        state = .connected(channel, scanInFlight: false)
        return [.send(frame)]
    }

    /// Opens a station message: number, decryption, time, signature, then the body.
    private func readStationMessage(_ frame: Data, _ channel: inout SecureChannel) throws -> StationMessage {
        let (number, plaintext) = try channel.open(frame)
        return try StationMessage.read(plaintext, number: number, transcript: channel.transcript,
                                       stationKey: stationKey, now: now())
    }

    private mutating func fail(_ error: Error) -> [PhoneAction] {
        state = .closed
        challenge = nil
        return [.close(error as? LinkError ?? .malformedMessage)]
    }
}

public enum PhoneLinkError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No challenge from the station yet, or a scan is still waiting for its result.
    case notReadyToScan
    /// The scan's report or signature has the wrong size.
    case invalidScan

    public var description: String {
        switch self {
        case .notReadyToScan:
            return "Wait for the station: no challenge yet, or the last scan has no result yet."
        case .invalidScan:
            return "This scan can't be sent: its report or signature has the wrong size."
        }
    }
}
