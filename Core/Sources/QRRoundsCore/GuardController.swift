import Foundation
import CryptoKit

/// The station a phone is paired with, as the phone saves it (Keychain, this device only): the
/// station's public key and Bonjour name from the pairing QR code, and the guard's name. Read back
/// with the same checks as when the pairing code was scanned.
public struct GuardPairing: Equatable {
    /// The only key the phone trusts for this station (pinned at pairing).
    public let stationKey: P256.Signing.PublicKey
    public let serviceName: String
    public let guardName: String

    /// Throws `PairingCodeError.invalidServiceName` or `PairedGuardsError.invalidName`.
    public init(stationKey: P256.Signing.PublicKey, serviceName: String, guardName: String) throws {
        try PairingCode.validateServiceName(serviceName)
        try GuardRecord.validateName(guardName)
        self.stationKey = stationKey
        self.serviceName = serviceName
        self.guardName = guardName
    }

    public static func == (lhs: GuardPairing, rhs: GuardPairing) -> Bool {
        lhs.stationKey.x963Representation == rhs.stationKey.x963Representation
            && lhs.serviceName == rhs.serviceName && lhs.guardName == rhs.guardName
    }
}

/// Saved as the station key (X9.63, 65 bytes), the Bonjour name and the guard's name.
extension GuardPairing: Codable {
    private enum CodingKeys: String, CodingKey {
        case stationKey, serviceName, guardName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keyBytes = try container.decode(Data.self, forKey: .stationKey)
        guard keyBytes.count == 65, let key = try? P256.Signing.PublicKey(x963Representation: keyBytes) else {
            throw DecodingError.dataCorruptedError(forKey: .stationKey, in: container, debugDescription: "Invalid key")
        }
        try self.init(stationKey: key, serviceName: container.decode(String.self, forKey: .serviceName),
                      guardName: container.decode(String.self, forKey: .guardName))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(stationKey.x963Representation, forKey: .stationKey)
        try container.encode(serviceName, forKey: .serviceName)
        try container.encode(guardName, forKey: .guardName)
    }
}

/// The last scan counter the phone used, as it saves it: exactly 8 bytes, big-endian.
public enum GuardCounter {
    public static func encode(_ counter: UInt64) -> Data {
        Data(bigEndian: counter)
    }

    /// Nil unless the data is exactly 8 bytes.
    public static func decode(_ data: Data) -> UInt64? {
        guard data.count == 8 else {
            return nil
        }
        return Data(data).readBigEndian(UInt64.self)
    }
}

/// Where the phone keeps what must survive a restart. The app's store is the Keychain (this device
/// only); the tests use memory. Each call must be durable when it returns, or throw.
public protocol GuardStore: AnyObject {
    func savePairing(_ pairing: GuardPairing) throws
    /// The counter is saved before a scan that uses it leaves the phone, so a counter is never used
    /// twice, even if the phone crashes.
    func saveCounter(_ counter: UInt64) throws
}

/// What the phone app must do after calling `GuardController`.
public enum GuardCommand: Equatable {
    /// Open a TCP connection to the station's Bonjour service with this name, peer-to-peer Wi-Fi
    /// allowed. Then call `connectionReady()`, or `connectionClosed()` if it fails or ends.
    case connect(serviceName: String)
    /// Write these bytes to the open connection.
    case send(Data)
    /// Close the connection. The controller already knows; don't call `connectionClosed()`.
    case disconnect
    /// Read the phone's position once (nil if location is off, refused or not available), then
    /// call `positionRead(_:)`.
    case readPosition
}

public enum GuardControllerError: Error, Equatable, Sendable, CustomStringConvertible {
    case alreadyPaired

    public var description: String {
        switch self {
        case .alreadyPaired:
            return "This phone is already paired with a station. Unpair it first."
        }
    }
}

/// The guard's phone without its screens, camera, GPS and network: pairing, connecting again after
/// any error, and one scan at a time. The app calls it for every network event and every tap, and
/// does what it returns. Unit-tested against a real `StationController`, in memory.
///
/// The guard's key signs inside `connectionReady()`/`received(_:)` (the handshake) and
/// `positionRead(_:)` (the scan). With the Secure Enclave key, Face ID shows there and the call
/// blocks until the guard answers: the app calls the controller off the main thread.
public struct GuardController {
    /// Waits after a lost connection before trying again: 2, 4, 8, 16, then every 30 seconds.
    public static let retryDelays: [TimeInterval] = [2, 4, 8, 16, 30]
    /// Time to find the station and open the connection, before the handshake's own 10 seconds.
    public static let connectTimeout: TimeInterval = 15
    /// Time for the station's answer once a scan has left. After it the connection is in doubt (it
    /// can die without either side noticing): the phone closes it and connects again.
    public static let answerTimeout: TimeInterval = 10

    public enum Status: Equatable {
        /// No station yet: scan the station's pairing code.
        case notPaired
        /// Finding the station on the network, then the handshake (Face ID).
        case connecting
        /// First pairing: show this code. The supervisor checks it is the same on the station.
        case waitingForApproval(comparisonCode: String)
        /// The pairing's answer was lost: the supervisor may have approved it. `checkPairing()` asks
        /// the station; `cancelPairing()` gives up.
        case pairingUnconfirmed
        /// Connected, with the station's challenge: the guard can scan.
        case ready
        /// A scan is on its way: position, Face ID, then the station's answer.
        case scanning(checkpoint: String)
        /// Not connected. Tries again at `retryAt`; nil waits for the guard (`connect()`).
        case disconnected(retryAt: Date?)
    }

    /// What happened to the last scan, for the guard.
    public enum Outcome: Equatable {
        /// The station accepted it: its sentence, with any warning.
        case accepted(String)
        /// The station refused it: its reason.
        case refused(String)
        /// The phone sent nothing: why.
        case notSent(String)
        /// Sent, but the connection ended before the answer: it may or may not count.
        case noAnswer(String)
    }

    public private(set) var status: Status
    public private(set) var pairing: GuardPairing?
    /// The last counter used (saved). The next scan uses `counter + 1`.
    public private(set) var counter: UInt64
    public private(set) var lastOutcome: Outcome?
    /// Why the last connection or pairing ended. Nil once connected.
    public private(set) var problem: String?

    private let signer: any ScanSigner
    private let store: GuardStore
    private let now: () -> Date
    private var link: PhoneLink?
    /// Set from `connect` until `connectionReady()`.
    private var connectingSince: Date?
    /// When the open connection's handshake started (`connectionReady()`).
    private var handshakeStartedAt: Date?
    private var mode = Mode.none
    private var pending: PendingScan?
    /// Connections lost in a row: picks the next retry delay.
    private var failures = 0

    private enum Mode {
        case none
        /// A first pairing. Saved only when the supervisor approves.
        case pairing(GuardPairing, codeShown: Bool)
        /// A pairing's answer was lost; no connection.
        case unconfirmed(GuardPairing)
        /// A normal connection, to ask the station whether it approved that pairing.
        case confirming(GuardPairing)
        case paired
    }

    private struct PendingScan {
        let code: String
        let checkpoint: Checkpoint
        /// When the signed scan left. Nil until then.
        var sentAt: Date?
        var sent: Bool {
            sentAt != nil
        }
    }

    /// `pairing` and `counter` as saved. A paired phone starts disconnected: call `connect()`.
    public init(signer: any ScanSigner, store: GuardStore, pairing: GuardPairing?, counter: UInt64,
                now: @escaping () -> Date = Date.init) {
        self.signer = signer
        self.store = store
        self.pairing = pairing
        self.counter = counter
        self.now = now
        status = pairing == nil ? .notPaired : .disconnected(retryAt: nil)
        mode = pairing == nil ? .none : .paired
    }

    /// The guard's public key, for its fingerprint (the station shows the same one).
    public var guardKey: P256.Signing.PublicKey {
        signer.publicKey
    }

    /// The checkpoint of the scan on its way, from `scan(code:)` until its answer: its name, and
    /// whether it checks the position (the app shows the consent screen again for a zone).
    public var pendingCheckpoint: Checkpoint? {
        pending?.checkpoint
    }

    // MARK: Pairing

    /// The guard scanned the station's pairing code, and typed their name. Throws
    /// `GuardControllerError.alreadyPaired`, `PairingCodeError` (not a pairing code, expired…) or
    /// `PairedGuardsError.invalidName`.
    public mutating func startPairing(code text: String, guardName: String) throws -> [GuardCommand] {
        guard pairing == nil else {
            throw GuardControllerError.alreadyPaired
        }
        let code = try PairingCode.parse(text, now: now())
        let candidate = try GuardPairing(stationKey: code.stationKey, serviceName: code.serviceName,
                                         guardName: guardName)
        let newLink = try PhoneLink(pairingWith: code, guardName: guardName, signer: signer, now: now)
        var commands = closeLink()
        commands += open(newLink, mode: .pairing(candidate, codeShown: false), serviceName: candidate.serviceName)
        return commands
    }

    /// After a pairing whose answer was lost: a normal connection. If the station had approved the
    /// phone, it is now paired. If the station closes the connection after the phone's identity, it
    /// doesn't know this phone: the guard pairs again. If it can't be reached, the question stays open.
    public mutating func checkPairing() -> [GuardCommand] {
        guard case let .unconfirmed(candidate) = mode else {
            return []
        }
        do {
            let newLink = try PhoneLink(connectingTo: candidate.stationKey, guardName: candidate.guardName,
                                        signer: signer, now: now)
            return open(newLink, mode: .confirming(candidate), serviceName: candidate.serviceName)
        } catch {
            mode = .none
            status = .notPaired
            problem = Self.sentence(for: error)
            return []
        }
    }

    /// The guard gives up a pairing in progress, or one whose answer was lost.
    public mutating func cancelPairing() -> [GuardCommand] {
        guard pairing == nil else {
            return []
        }
        let commands = closeLink()
        mode = .none
        status = .notPaired
        problem = nil
        return commands
    }

    // MARK: Connection

    /// Connects to the paired station: at launch, when the app comes back to the screen, or when the
    /// guard taps Connect. Every connection is a new handshake, so Face ID is asked.
    public mutating func connect() -> [GuardCommand] {
        guard let pairing, link == nil, case .disconnected = status else {
            return []
        }
        do {
            let newLink = try PhoneLink(connectingTo: pairing.stationKey, guardName: pairing.guardName,
                                        signer: signer, now: now)
            return open(newLink, mode: .paired, serviceName: pairing.serviceName)
        } catch {
            problem = Self.sentence(for: error)
            return []
        }
    }

    /// The connection is open: the handshake starts.
    public mutating func connectionReady() -> [GuardCommand] {
        guard var current = link, connectingSince != nil else {
            return []
        }
        connectingSince = nil
        handshakeStartedAt = now()
        let actions = current.start()
        link = current
        return handle(actions)
    }

    /// Bytes from the station. May ask for Face ID (the handshake): call it off the main thread.
    public mutating func received(_ bytes: Data) -> [GuardCommand] {
        guard var current = link, connectingSince == nil else {
            return []
        }
        let actions = current.receive(bytes)
        link = current
        return handle(actions)
    }

    /// The connection could not open, or ended (network lost, or the station closed it).
    public mutating func connectionClosed() -> [GuardCommand] {
        guard let current = link else {
            return []
        }
        guard connectingSince == nil else {
            return ended(Self.notFound, linkError: .connectionLost, closeConnection: false)
        }
        // Closed after the guard's signed identity and before any challenge: the station refused
        // this phone (it says no more, so that nobody can probe it). Unless the station's 10 seconds
        // for a handshake had run out: then Face ID was too slow, and the phone tries again.
        guard current.identitySent, status == .connecting else {
            return ended(LinkError.connectionLost.description, linkError: .connectionLost, closeConnection: false)
        }
        let started = handshakeStartedAt ?? now()
        guard now().timeIntervalSince(started) <= Handshake.timeout else {
            return ended("The station stopped waiting for this phone (more than 10 seconds, often a slow Face ID). "
                         + "The phone will try again.", linkError: .connectionLost, closeConnection: false)
        }
        return ended(LinkError.connectionLost.description, linkError: .connectionLost, closeConnection: false,
                     refusedByStation: true)
    }

    /// Call it every second while the app is on screen: the time limits, and the next try.
    public mutating func tick() -> [GuardCommand] {
        var commands: [GuardCommand] = []
        if let since = connectingSince {
            if now().timeIntervalSince(since) > Self.connectTimeout {
                commands += ended(Self.notFound, linkError: .connectionLost, closeConnection: true)
            }
        } else if var current = link {
            let actions = current.tick()
            link = current
            commands += handle(actions)
            // No answer to a scan: without this, "Scan checkpoint" would wait for good.
            if let sentAt = pending?.sentAt, now().timeIntervalSince(sentAt) > Self.answerTimeout {
                commands += ended("The station didn't answer the scan within 10 seconds, so the connection is in "
                                  + "doubt. The phone will connect again.", linkError: .connectionLost,
                                  closeConnection: true)
            }
        }
        if case let .disconnected(retryAt?) = status, now() >= retryAt {
            commands += connect()
        }
        return commands
    }

    // MARK: Scans

    /// The camera (or, in the Simulator, the paste field) read this text. The code is checked here,
    /// with the pinned station key, first: a fake or foreign code is refused before any GPS reading
    /// and before Face ID. Then the app reads the position once (`readPosition`).
    public mutating func scan(code text: String) -> [GuardCommand] {
        guard case .ready = status, let pairing, link?.challenge != nil else {
            lastOutcome = .notSent("Not ready: wait until the station is connected, then scan again. Nothing was sent.")
            return []
        }
        let checkpoint: Checkpoint
        do {
            checkpoint = try CheckpointCode.verify(text, stationKey: pairing.stationKey)
        } catch {
            lastOutcome = .notSent(Self.sentence(forCode: error))
            return []
        }
        pending = PendingScan(code: text, checkpoint: checkpoint, sentAt: nil)
        status = .scanning(checkpoint: checkpoint.name)
        lastOutcome = nil
        return [.readPosition]
    }

    /// The position for the pending scan (nil if there is none). At a checkpoint with a zone, no
    /// position means nothing is sent. Then the guard's key signs (Face ID: this call blocks until
    /// the guard answers, so call it off the main thread), the counter is saved, and the scan is sent.
    /// If Face ID is cancelled or fails, nothing is sent and the challenge stays for the next try.
    public mutating func positionRead(_ fix: GeoFix?) -> [GuardCommand] {
        guard let scan = pending, !scan.sent, case .scanning = status, let pairing, var current = link,
              let challenge = current.challenge else {
            return []
        }
        if scan.checkpoint.zone != nil, fix == nil {
            return notSent("\(scan.checkpoint.name) checks your position, and the phone has none (location off, "
                + "refused or unavailable). Nothing was sent.")
        }
        // Never wraps around (a counter used twice is a replay): unreachable in practice.
        guard counter < UInt64.max else {
            return notSent("This phone has used all its scan numbers: unpair it, then pair it again.")
        }
        let next = counter + 1
        let draft: ScanDraft
        do {
            draft = try ScanDraft.make(checkpointCode: scan.code, stationKey: pairing.stationKey,
                                       challenge: challenge, location: fix, counter: next, now: now())
        } catch {
            return notSent(Self.sentence(forCode: error))
        }
        let signed: SignedScan
        do {
            signed = try draft.signed(with: signer)
        } catch {
            return notSent(LinkError.guardSigningFailed.description)
        }
        do {
            try store.saveCounter(next)
        } catch {
            return notSent("The phone couldn't save its scan counter, so nothing was sent.")
        }
        counter = next
        let actions: [PhoneAction]
        do {
            actions = try current.send(signed)
        } catch {
            return notSent(Self.sentence(for: error))
        }
        link = current
        if actions.contains(where: { if case .send = $0 { return true } else { return false } }) {
            let sentAt = now()
            pending?.sentAt = sentAt
        }
        return handle(actions)
    }

    // MARK: Steps

    private mutating func open(_ newLink: PhoneLink, mode newMode: Mode, serviceName: String) -> [GuardCommand] {
        link = newLink
        mode = newMode
        connectingSince = now()
        handshakeStartedAt = nil
        status = .connecting
        return [.connect(serviceName: serviceName)]
    }

    /// Ends the current connection, if any, without changing the status.
    private mutating func closeLink() -> [GuardCommand] {
        guard link != nil else {
            return []
        }
        link = nil
        connectingSince = nil
        handshakeStartedAt = nil
        pending = nil
        return [.disconnect]
    }

    private mutating func handle(_ actions: [PhoneAction]) -> [GuardCommand] {
        var commands: [GuardCommand] = []
        for action in actions {
            switch action {
            case let .send(bytes):
                commands.append(.send(bytes))
            case let .show(event):
                commands += show(event)
            case let .close(reason):
                commands += ended(reason.description, linkError: reason, closeConnection: true)
            }
            if link == nil {
                break
            }
        }
        return commands
    }

    private mutating func show(_ event: PhoneEvent) -> [GuardCommand] {
        switch event {
        case let .comparisonCode(code):
            guard case let .pairing(candidate, _) = mode else {
                return []
            }
            mode = .pairing(candidate, codeShown: true)
            status = .waitingForApproval(comparisonCode: code)
            return []
        case .paired:
            guard case let .pairing(candidate, _) = mode else {
                return []
            }
            return confirm(candidate)
        case .readyToScan:
            if case let .confirming(candidate) = mode {
                let commands = confirm(candidate)
                guard pairing != nil else {
                    return commands
                }
            }
            failures = 0
            problem = nil
            status = .ready
            return []
        case let .scanResult(result):
            pending = nil
            lastOutcome = result.accepted ? .accepted(result.message) : .refused(result.message)
            status = .ready
            return []
        }
    }

    /// The station has this phone: the pairing is saved before anything else. If it can't be saved,
    /// the phone disconnects (fail secure): the supervisor revokes it and the guard pairs again.
    private mutating func confirm(_ candidate: GuardPairing) -> [GuardCommand] {
        do {
            try store.saveCounter(0)
            try store.savePairing(candidate)
        } catch {
            let commands = closeLink()
            mode = .none
            status = .notPaired
            problem = "The phone couldn't save the pairing. Ask the supervisor to revoke this phone, then pair again."
            return commands
        }
        pairing = candidate
        counter = 0
        mode = .paired
        status = .connecting
        problem = nil
        return []
    }

    /// The connection ended. What comes next depends on what it was for.
    private mutating func ended(_ reason: String, linkError: LinkError, closeConnection: Bool,
                                refusedByStation: Bool = false) -> [GuardCommand] {
        let commands: [GuardCommand] = closeConnection && link != nil ? [.disconnect] : []
        link = nil
        connectingSince = nil
        handshakeStartedAt = nil
        if let scan = pending {
            lastOutcome = scan.sent
                ? .noAnswer("The connection ended before the station answered: this scan may not count. Scan "
                    + "\(scan.checkpoint.name) again when connected.")
                : .notSent("The connection ended: nothing was sent. Scan again when connected.")
            pending = nil
        }
        problem = reason
        switch mode {
        case .none, .unconfirmed:
            status = pairing == nil ? .notPaired : .disconnected(retryAt: nil)
        case let .pairing(candidate, codeShown):
            if codeShown, linkError != .pairingRejected {
                // The supervisor may have approved it, and the answer was lost (J2, known limits).
                mode = .unconfirmed(candidate)
                status = .pairingUnconfirmed
            } else {
                mode = .none
                status = .notPaired
            }
        case let .confirming(candidate):
            if refusedByStation {
                mode = .none
                status = .notPaired
                problem = "The station did not accept this phone: pair again."
            } else {
                // Not found, Face ID cancelled…: the question is still open.
                mode = .unconfirmed(candidate)
                status = .pairingUnconfirmed
            }
        case .paired:
            failures += 1
            if linkError == .guardSigningFailed {
                // The guard cancelled Face ID: don't ask again until they tap Connect.
                status = .disconnected(retryAt: nil)
            } else if refusedByStation {
                // Trying again would ask for Face ID again and again: wait for the guard.
                status = .disconnected(retryAt: nil)
                problem = "The station closed the connection after checking this phone: the supervisor may have "
                    + "revoked it. Ask them, then tap Connect."
            } else {
                let delay = Self.retryDelays[min(failures, Self.retryDelays.count) - 1]
                status = .disconnected(retryAt: now().addingTimeInterval(delay))
            }
        }
        return commands
    }

    private mutating func notSent(_ reason: String) -> [GuardCommand] {
        pending = nil
        lastOutcome = .notSent(reason)
        // The challenge was not used: the guard can scan again.
        status = .ready
        return []
    }

    private static let notFound = "The station was not found on the network. Check that its app is open and "
        + "that this phone's Wi-Fi is on."

    /// The errors the steps above can meet; anything else gets a plain sentence, never its details.
    private static func sentence(for error: Error) -> String {
        switch error {
        case let error as LinkError:
            return error.description
        case let error as PhoneLinkError:
            return error.description
        case let error as PairedGuardsError:
            return error.description
        default:
            return "Something went wrong. Nothing was sent."
        }
    }

    static func sentence(forCode error: Error) -> String {
        switch error as? CheckpointCodeError {
        case .notACheckpointCode?:
            return "This QR code is not a QR Rounds checkpoint. Nothing was sent."
        case .invalidSignature?:
            return "This checkpoint code is not signed by your station: it may be a fake. Nothing was sent."
        case .invalidCheckpoint?:
            return "This checkpoint code is damaged. Nothing was sent."
        case nil:
            return "This checkpoint code can't be used. Nothing was sent."
        }
    }
}
