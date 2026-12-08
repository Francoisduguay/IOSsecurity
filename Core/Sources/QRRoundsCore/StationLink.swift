import Foundation
import CryptoKit

/// The app's number for one network connection (any number, unique while the connection is open).
public typealias ConnectionID = Int

/// What the station app must do after calling `StationLink`.
public enum StationAction: Equatable {
    /// Write these bytes to this connection (one complete frame).
    case send(Data, to: ConnectionID)
    /// Show this to the supervisor, or write it in the log.
    case show(StationEvent)
    /// Close this connection. The reason goes in the station's log.
    case close(ConnectionID, LinkError)
}

public enum StationEvent: Equatable {
    /// First pairing: show the guard's name and the comparison code, with Approve and Reject. The
    /// guard's phone shows the same code if nobody is in the middle.
    case pairingRequest(ConnectionID, guardName: String, comparisonCode: String)
    /// The pairing code on screen was used by an attempt (whatever its result): show the new one
    /// from `pairingCode()`.
    case pairingCodeUsed
    /// A pairing attempt failed, and why: a wrong, expired or used code, a phone already paired, a
    /// bad signature, the supervisor rejected it or didn't answer in time, or the phone left.
    /// Nothing was registered.
    case pairingFailed(ConnectionID, LinkError)
    case guardPaired(GuardRecord)
    case guardConnected(GuardRecord)
    /// A connected phone's connection ended, and why (`.connectionLost` if the phone left or the
    /// network failed).
    case guardDisconnected(GuardRecord, LinkError)
    /// A connection was closed before any guard was identified on it: a failed handshake, an
    /// unknown phone, a bad signature, too many connections.
    case connectionRefused(ConnectionID, LinkError)
    /// A scan was checked: write it in the round log (`ScanVerdict` keeps the signed report).
    case scanChecked(GuardRecord, ScanVerdict)
}

/// Station side of the secure link: every connection, the paired phones, the pairing code, the
/// checkpoints and the scan verifier. A state machine with no networking: the app gives it what
/// happens on the network, and does what it returns (send, show, close).
///
/// Denial of service (slide 14): at most `maxConnections` connections; a handshake must finish
/// within 10 seconds; frames are limited to 64 KiB; cheap checks run before expensive ones; one
/// scan at a time per phone (each scan needs the single-use challenge from the previous answer).
public struct StationLink {
    /// Connections open at the same time, at most.
    public static let maxConnections = 16
    /// How long the supervisor has to approve a pairing, in seconds.
    public static let approvalTimeout: TimeInterval = 120

    /// The station's checkpoints (add, regenerate, remove: see `CheckpointRegistry`).
    public var checkpoints: CheckpointRegistry
    public private(set) var guards: PairedGuards
    /// The station's Bonjour name, written in pairing codes.
    public let serviceName: String

    private let stationKey: P256.Signing.PrivateKey
    private var verifier: ScanVerifier
    private var pairing = PairingOffers()
    private var sessions: [ConnectionID: Session] = [:]
    private let now: () -> Date

    private struct Session {
        var frames = FrameDecoder()
        var state: State
        let openedAt: Date

        /// The guard on this connection, once its identity is checked.
        var guardRecord: GuardRecord? {
            switch state {
            case .awaitingHello, .awaitingIdentity:
                return nil
            case let .awaitingApproval(_, record, _), let .connected(_, record):
                return record
            }
        }
    }

    private enum State {
        case awaitingHello
        case awaitingIdentity(SecureChannel, comparisonCode: String)
        case awaitingApproval(SecureChannel, GuardRecord, since: Date)
        case connected(SecureChannel, GuardRecord)
    }

    /// `lastCounters`: each paired phone's last accepted scan counter, from the station's backup.
    /// Throws `PairingCodeError.invalidServiceName` if the Bonjour name breaks the name rules.
    public init(stationKey: P256.Signing.PrivateKey, serviceName: String,
                checkpoints: CheckpointRegistry = CheckpointRegistry(), guards: PairedGuards = PairedGuards(),
                lastCounters: [Data: UInt64] = [:], now: @escaping () -> Date = Date.init) throws {
        try PairingCode.validateServiceName(serviceName)
        self.stationKey = stationKey
        self.serviceName = serviceName
        self.checkpoints = checkpoints
        self.guards = guards
        self.now = now
        verifier = ScanVerifier(stationKey: stationKey.publicKey, now: now)
        verifier.restore(lastCounters: lastCounters.filter { guards.record(id: $0.key) != nil })
    }

    public var stationPublicKey: P256.Signing.PublicKey {
        stationKey.publicKey
    }

    public var openConnections: Int {
        sessions.count
    }

    /// The phones connected right now, in connection order.
    public var connectedGuards: [GuardRecord] {
        sessions.sorted { $0.key < $1.key }.compactMap { entry -> GuardRecord? in
            if case let .connected(_, record) = entry.value.state { return record }
            return nil
        }
    }

    /// The highest scan counter accepted from each paired phone, for the station's backup.
    public var lastCounters: [Data: UInt64] {
        verifier.lastCounters.filter { guards.record(id: $0.key) != nil }
    }

    /// The pairing code to show now: a new one after every pairing attempt, and every 5 minutes.
    public mutating func pairingCode() -> PairingCode {
        pairing.code(stationKey: stationKey.publicKey, serviceName: serviceName, now: now())
    }

    /// The supervisor closed the pairing screen: the code on it stops working at once.
    public mutating func closePairing() {
        pairing.cancel()
    }

    /// The text of a checkpoint's QR code, signed with the station's key.
    /// Throws `CheckpointRegistryError.unknownCheckpoint`.
    public func checkpointCode(for id: String) throws -> String {
        try checkpoints.code(for: id, signingKey: stationKey)
    }

    /// Corrects a paired guard's name. The phone's open connection uses the new name at once.
    /// Throws `PairedGuardsError.unknownGuard` or `.invalidName`.
    @discardableResult
    public mutating func renameGuard(id: Data, to name: String) throws -> GuardRecord {
        let renamed = try guards.rename(id: id, to: name)
        for (connection, session) in sessions {
            if case let .connected(channel, record) = session.state, record.id == id {
                sessions[connection]?.state = .connected(channel, renamed)
            }
        }
        return renamed
    }

    /// A phone opened a connection.
    public mutating func connectionOpened(_ id: ConnectionID) -> [StationAction] {
        guard sessions[id] == nil else {
            return []
        }
        guard sessions.count < Self.maxConnections else {
            return [.close(id, .tooManyConnections), .show(.connectionRefused(id, .tooManyConnections))]
        }
        sessions[id] = Session(state: .awaitingHello, openedAt: now())
        return []
    }

    /// The network connection ended (the phone left, or the app closed it).
    public mutating func connectionClosed(_ id: ConnectionID) -> [StationAction] {
        guard let session = sessions.removeValue(forKey: id) else {
            return []
        }
        switch session.state {
        case .awaitingHello, .awaitingIdentity:
            // The phone left during the handshake: nothing to report.
            return []
        case .awaitingApproval:
            return [.show(.pairingFailed(id, .connectionLost))]
        case let .connected(_, record):
            return [.show(.guardDisconnected(record, .connectionLost))]
        }
    }

    /// Bytes received on a connection.
    public mutating func received(_ bytes: Data, on id: ConnectionID) -> [StationAction] {
        guard var session = sessions[id] else {
            return []
        }
        let frames: [Data]
        do {
            frames = try session.frames.append(bytes)
        } catch {
            return close(id, error)
        }
        sessions[id] = session
        var actions: [StationAction] = []
        for frame in frames where sessions[id] != nil {
            do {
                actions += try handle(frame, on: id)
            } catch {
                actions += close(id, error)
            }
        }
        return actions
    }

    /// The supervisor pressed Approve: the phone is paired, and gets its first scan challenge.
    public mutating func approvePairing(on id: ConnectionID) -> [StationAction] {
        guard case let .awaitingApproval(channel, record, since)? = sessions[id]?.state else {
            return []
        }
        guard now().timeIntervalSince(since) <= Self.approvalTimeout else {
            return close(id, LinkError.approvalTimeout)
        }
        do {
            guard guards.record(id: record.id) == nil else {
                throw LinkError.alreadyPaired
            }
            let actions = try startScanning(record, channel: channel, on: id, after: [.pairingApproved])
            // The guard's key is registered only now, after the supervisor's approval.
            try guards.add(record)
            return actions + [.show(.guardPaired(record))]
        } catch {
            return close(id, error)
        }
    }

    /// The supervisor pressed Reject: the phone is told, and the connection closed.
    public mutating func rejectPairing(on id: ConnectionID) -> [StationAction] {
        guard case .awaitingApproval(var channel, _, _)? = sessions[id]?.state else {
            return []
        }
        let notice = (try? seal(.pairingRejected, &channel)).map { [StationAction.send($0, to: id)] } ?? []
        return notice + close(id, LinkError.pairingRejected)
    }

    /// Revokes a paired phone: it is removed from the list and its connections are closed at once.
    /// Throws `PairedGuardsError.unknownGuard` if no phone has this key.
    public mutating func revoke(guardID: Data) throws -> [StationAction] {
        try guards.remove(id: guardID)
        var actions: [StationAction] = []
        for (id, session) in sessions.sorted(by: { $0.key < $1.key }) where session.guardRecord?.id == guardID {
            actions += close(id, LinkError.guardRevoked)
        }
        return actions
    }

    /// Call it every second or so: closes handshakes older than 10 seconds and pairings not approved
    /// within 2 minutes.
    public mutating func tick() -> [StationAction] {
        let time = now()
        var actions: [StationAction] = []
        for (id, session) in sessions.sorted(by: { $0.key < $1.key }) {
            switch session.state {
            case .awaitingHello, .awaitingIdentity:
                if time.timeIntervalSince(session.openedAt) > Handshake.timeout {
                    actions += close(id, LinkError.handshakeTimeout)
                }
            case let .awaitingApproval(_, _, since):
                if time.timeIntervalSince(since) > Self.approvalTimeout {
                    actions += close(id, LinkError.approvalTimeout)
                }
            case .connected:
                break
            }
        }
        return actions
    }

    // MARK: Steps

    private mutating func handle(_ frame: Data, on id: ConnectionID) throws -> [StationAction] {
        guard let session = sessions[id] else {
            return []
        }
        switch session.state {
        case .awaitingHello:
            return try handleHello(frame, on: id)
        case .awaitingIdentity(var channel, let comparisonCode):
            guard case .identity(let identity) = try PhoneMessage.read(try channel.open(frame).plaintext) else {
                throw LinkError.unexpectedMessage
            }
            return try handleIdentity(identity, channel: channel, comparisonCode: comparisonCode, on: id)
        case .awaitingApproval:
            // The phone must wait for the supervisor.
            throw LinkError.unexpectedMessage
        case .connected(var channel, let record):
            guard case .scan(let scan) = try PhoneMessage.read(try channel.open(frame).plaintext) else {
                throw LinkError.unexpectedMessage
            }
            return try handleScan(scan, channel: channel, record: record, on: id)
        }
    }

    /// Handshake steps 1 to 3, station side: check the Hello, answer with a signed StationHello,
    /// derive the session keys.
    private mutating func handleHello(_ frame: Data, on id: ConnectionID) throws -> [StationAction] {
        let time = now()
        let hello = try Hello.parse(frame, now: time)
        let ephemeralKey = P256.KeyAgreement.PrivateKey()
        let body = HelloFields.encode(type: HelloFields.stationHelloType, ephemeralKey: ephemeralKey.publicKey,
                                      random: SecureRandom.bytes(Handshake.randomSize), now: time)
        let transcript = Handshake.transcriptHash(stationKey: stationKey.publicKey, hello: hello.bytes,
                                                  stationHelloBody: body)
        let signature = try stationKey.signature(for: Handshake.stationSigningInput(transcript))
        let secrets = try Handshake.sessionSecrets(ourKey: ephemeralKey, theirKey: hello.fields.ephemeralKey,
                                                   transcript: transcript)
        // The ephemeral private key is never stored: it is dropped when this function returns.
        let channel = SecureChannel(transcript: transcript, sendKey: secrets.stationToPhone,
                                    receiveKey: secrets.phoneToStation)
        sessions[id]?.state = .awaitingIdentity(channel, comparisonCode: secrets.comparisonCode)
        return [.send(Frame.encode(body + signature.rawRepresentation), to: id)]
    }

    /// Handshake step 4, station side: who is this phone, and may it connect?
    private mutating func handleIdentity(_ identity: GuardIdentity, channel: SecureChannel, comparisonCode: String,
                                         on id: ConnectionID) throws -> [StationAction] {
        let key = identity.guardKey.x963Representation
        // Checked last, after the cheap checks: verifying a signature costs the most.
        func signatureIsValid() -> Bool {
            identity.guardKey.isValidSignature(identity.signature, for: Handshake.guardSigningInput(channel.transcript))
        }
        guard let proof = identity.pairingProof else {
            // Reconnection: the key must be one the supervisor approved, and the signature must
            // cover this connection's transcript (with the station's fresh challenge).
            guard let record = guards.record(id: key) else {
                throw LinkError.unknownPhone
            }
            guard signatureIsValid() else {
                throw LinkError.badGuardSignature
            }
            return replaceOtherConnections(of: record, keeping: id)
                + (try startScanning(record, channel: channel, on: id))
                + [.show(.guardConnected(record))]
        }
        // A pairing attempt: it uses up the code on screen, whatever happens next.
        var actions: [StationAction] = [.show(.pairingCodeUsed)]
        do {
            try pairing.redeem(proof, transcript: channel.transcript, guardKey: key, now: now())
            guard guards.record(id: key) == nil else {
                throw LinkError.alreadyPaired
            }
            guard signatureIsValid() else {
                throw LinkError.badGuardSignature
            }
            let record = try GuardRecord(name: identity.name, publicKey: identity.guardKey)
            let approvalStartedAt = now()
            sessions[id]?.state = .awaitingApproval(channel, record, since: approvalStartedAt)
            actions.append(.show(.pairingRequest(id, guardName: record.name, comparisonCode: comparisonCode)))
        } catch {
            actions += close(id, error, pairing: true)
        }
        return actions
    }

    /// A scan from a connected phone: check it, answer with the result and the next challenge.
    private mutating func handleScan(_ scan: SignedScan, channel: SecureChannel, record: GuardRecord,
                                     on id: ConnectionID) throws -> [StationAction] {
        var channel = channel
        let verdict = verifier.verify(scan, guardKey: record.publicKey, registry: checkpoints)
        let result = ScanResultMessage(accepted: Self.isAccepted(verdict), message: Self.sentence(for: verdict),
                                       nextChallenge: verifier.issueChallenge(for: record.publicKey))
        let frame = try seal(.scanResult(result), &channel)
        sessions[id]?.state = .connected(channel, record)
        return [.show(.scanChecked(record, verdict)), .send(frame, to: id)]
    }

    /// Sends `messages`, then the first scan challenge, and marks the connection as ready for scans.
    private mutating func startScanning(_ record: GuardRecord, channel: SecureChannel, on id: ConnectionID,
                                        after messages: [StationMessage] = []) throws -> [StationAction] {
        var channel = channel
        var actions: [StationAction] = []
        for message in messages + [.scanChallenge(verifier.issueChallenge(for: record.publicKey))] {
            actions.append(.send(try seal(message, &channel), to: id))
        }
        sessions[id]?.state = .connected(channel, record)
        return actions
    }

    /// One phone, one connection: a newer connection of the same phone closes the older ones.
    private mutating func replaceOtherConnections(of record: GuardRecord, keeping id: ConnectionID) -> [StationAction] {
        var actions: [StationAction] = []
        for (other, session) in sessions.sorted(by: { $0.key < $1.key })
        where other != id && session.guardRecord?.id == record.id {
            actions += close(other, LinkError.replacedByNewConnection)
        }
        return actions
    }

    /// A signed, encrypted station message, as the next message of `channel`.
    private func seal(_ message: StationMessage, _ channel: inout SecureChannel) throws -> Data {
        let plaintext = try message.plaintext(number: channel.nextSendNumber, transcript: channel.transcript,
                                              stationKey: stationKey, now: now())
        return Frame.encode(try channel.seal(plaintext))
    }

    /// Closes a connection, and says what it was: a connected guard, a pairing attempt (`pairing`, or
    /// waiting for approval), or a connection refused before any guard was identified.
    private mutating func close(_ id: ConnectionID, _ error: Error, pairing: Bool = false) -> [StationAction] {
        guard let session = sessions.removeValue(forKey: id) else {
            return []
        }
        let reason = error as? LinkError ?? .malformedMessage
        let event: StationEvent
        switch session.state {
        case let .connected(_, record):
            event = .guardDisconnected(record, reason)
        case .awaitingApproval:
            event = .pairingFailed(id, reason)
        case .awaitingHello, .awaitingIdentity:
            event = pairing ? .pairingFailed(id, reason) : .connectionRefused(id, reason)
        }
        return [.close(id, reason), .show(event)]
    }

    static func isAccepted(_ verdict: ScanVerdict) -> Bool {
        if case .accepted = verdict { return true }
        return false
    }

    /// The sentence the phone shows: "Accepted: Main entrance." (with any warnings), or the reason
    /// for the refusal.
    static func sentence(for verdict: ScanVerdict) -> String {
        switch verdict {
        case .accepted(let scan):
            return (["Accepted: \(scan.checkpoint.name)."] + scan.warnings.map(\.description)).joined(separator: " ")
        case .rejected(let reason):
            return reason.description
        }
    }
}
