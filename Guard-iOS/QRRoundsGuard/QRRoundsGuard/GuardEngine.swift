import Foundation
import Network
import os
import QRRoundsCore

/// Runs `GuardController` (Core) and the connection to the station, all on one serial queue.
///
/// Why a queue of its own: the guard's key signs inside the controller (each handshake and each
/// scan), and with the Secure Enclave key that call waits until the guard looks at the phone (Face
/// ID). It must not freeze the screen. The controller, the `NWConnection` and its callbacks, and the
/// one-second tick all run on this queue, so nothing is shared between threads. The screens get a
/// copy of the state after every step (`Snapshot`), on the main actor.
///
/// It only moves bytes and runs what the controller returns: every decision is in Core, with tests.
final class GuardEngine: @unchecked Sendable {
    /// The controller's state, for the screens.
    struct Snapshot: Equatable {
        /// Increases with every step: an older snapshot never replaces a newer one.
        var number: Int
        var status: GuardController.Status
        var pairing: GuardPairing?
        var counter: UInt64
        var lastOutcome: GuardController.Outcome?
        var problem: String?
        /// iOS refused local network access to the app (Settings › Privacy & Security › Local Network).
        var localNetworkDenied: Bool
    }

    /// Bytes read at most per receive. Frames are 64 KiB at most, and Core checks every header.
    private static let receiveSize = 65_536

    /// Set before `start()`. Called on the main actor after every step.
    var onSnapshot: (@MainActor (Snapshot) -> Void)?
    /// Set before `start()`. The controller wants one position: answer with `positionRead(_:)`. True
    /// when the checkpoint has a zone (without a position, nothing will be sent).
    var onReadPosition: (@MainActor (Bool) -> Void)?

    private let queue = DispatchQueue(label: "QRRoundsGuard.engine", qos: .userInitiated)
    private var controller: GuardController
    private var connection: NWConnection?
    /// Changes with every new or closed connection: callbacks of an older connection are ignored.
    private var connectionNumber = 0
    private var timer: DispatchSourceTimer?
    private var localNetworkDenied = false
    private var snapshotNumber = 0
    private let logger = Logger(subsystem: "QRRoundsGuard", category: "network")

    init(controller: GuardController) {
        self.controller = controller
    }

    // MARK: Called from the screens (any thread)

    /// Starts the tick, and connects if the phone is paired.
    func start() {
        queue.async {
            self.startTimer()
            self.step { $0.connect() }
        }
    }

    /// The app left the screen: no tick, so no new connection, until it comes back. iOS suspends the
    /// app; a connection it cuts meanwhile is noticed when the app comes back.
    func pause() {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
        }
    }

    func resume() {
        queue.async {
            self.startTimer()
            self.step { $0.tick() }
        }
    }

    func connect() {
        perform { $0.connect() }
    }

    func checkPairing() {
        perform { $0.checkPairing() }
    }

    func cancelPairing() {
        perform { $0.cancelPairing() }
    }

    func scan(code: String) {
        perform { $0.scan(code: code) }
    }

    func positionRead(_ fix: GeoFix?) {
        perform { $0.positionRead(fix) }
    }

    /// Starts a pairing. If the code or the name is refused, `failed` gets the error, on the main actor.
    func startPairing(code: String, guardName: String, failed: @escaping @MainActor (Error) -> Void) {
        queue.async {
            do {
                let commands = try self.controller.startPairing(code: code, guardName: guardName)
                self.execute(commands)
                self.publish()
            } catch {
                Task { @MainActor in
                    failed(error)
                }
            }
        }
    }

    /// Unpairing: the connection closes and nothing runs any more. Then `done`, on the main actor.
    func stop(then done: @escaping @MainActor () -> Void) {
        queue.async {
            self.timer?.cancel()
            self.timer = nil
            self.onSnapshot = nil
            self.onReadPosition = nil
            self.closeConnection()
            Task { @MainActor in
                done()
            }
        }
    }

    // MARK: Steps (on the queue)

    private func perform(_ call: @escaping (inout GuardController) -> [GuardCommand]) {
        queue.async {
            self.step(call)
        }
    }

    /// Calls the controller, does what it returns, and shows the new state.
    private func step(_ call: (inout GuardController) -> [GuardCommand]) {
        let commands = call(&controller)
        execute(commands)
        publish()
    }

    private func execute(_ commands: [GuardCommand]) {
        for command in commands {
            switch command {
            case let .connect(serviceName):
                open(serviceName)
            case let .send(bytes):
                send(bytes)
            case .disconnect:
                closeConnection()
            case .readPosition:
                let needsPosition = controller.pendingCheckpoint?.zone != nil
                if let onReadPosition {
                    Task { @MainActor in
                        onReadPosition(needsPosition)
                    }
                }
            }
        }
    }

    private func publish() {
        snapshotNumber += 1
        let snapshot = Snapshot(number: snapshotNumber, status: controller.status, pairing: controller.pairing,
                                counter: controller.counter, lastOutcome: controller.lastOutcome,
                                problem: controller.problem, localNetworkDenied: localNetworkDenied)
        if let onSnapshot {
            Task { @MainActor in
                onSnapshot(snapshot)
            }
        }
    }

    private func startTimer() {
        guard timer == nil else {
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in
            self?.step { $0.tick() }
        }
        timer.resume()
        self.timer = timer
    }

    // MARK: Network (on the queue)

    /// A TCP connection to the station's Bonjour service, peer-to-peer Wi-Fi allowed (so the phone
    /// can reach the Mac even when the site's Wi-Fi keeps devices apart).
    private func open(_ serviceName: String) {
        closeConnection()
        connectionNumber += 1
        let number = connectionNumber
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let endpoint = NWEndpoint.service(name: serviceName, type: "_qrrounds._tcp", domain: "local.", interface: nil)
        let connection = NWConnection(to: endpoint, using: parameters)
        connection.stateUpdateHandler = { [weak self] state in
            self?.connectionChanged(state, number)
        }
        self.connection = connection
        connection.start(queue: queue)
    }

    private func connectionChanged(_ state: NWConnection.State, _ number: Int) {
        guard number == connectionNumber, connection != nil else {
            return
        }
        switch state {
        case .ready:
            localNetworkDenied = false
            step { $0.connectionReady() }
            receive(number)
        case .waiting(let error):
            // Not reachable now (station closed, Wi-Fi off, or local network access refused): this
            // connection ends, and the controller tries again later with a new one.
            if case let .dns(code) = error, code == -65570 {
                // kDNSServiceErr_PolicyDenied (dns_sd.h): iOS refused local network access to the app.
                localNetworkDenied = true
            }
            logger.info("Connection waiting: \(error.localizedDescription, privacy: .private)")
            lost(number)
        case .failed(let error):
            logger.info("Connection failed: \(error.localizedDescription, privacy: .private)")
            lost(number)
        case .cancelled:
            lost(number)
        default:
            break
        }
    }

    private func receive(_ number: Int) {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: Self.receiveSize) {
            [weak self] data, _, isComplete, error in
            guard let self, number == self.connectionNumber else {
                return
            }
            if let data, !data.isEmpty {
                // May ask for Face ID (the handshake): this queue waits, the screen doesn't.
                self.step { $0.received(data) }
            }
            if isComplete || error != nil {
                self.lost(number)
            } else if number == self.connectionNumber, self.connection != nil {
                self.receive(number)
            }
        }
    }

    private func send(_ bytes: Data) {
        let number = connectionNumber
        connection?.send(content: bytes, completion: .contentProcessed { [weak self] error in
            guard let self, error != nil else {
                return
            }
            self.lost(number)
        })
    }

    /// The connection ended without the controller asking: tell it (fail secure: it never goes on
    /// with a connection in doubt, the next one is a new handshake).
    private func lost(_ number: Int) {
        guard number == connectionNumber, let connection else {
            return
        }
        self.connection = nil
        connectionNumber += 1
        connection.cancel()
        step { $0.connectionClosed() }
    }

    /// The controller closed the connection: it already knows, so `connectionClosed()` is not called.
    private func closeConnection() {
        guard let connection else {
            return
        }
        self.connection = nil
        connectionNumber += 1
        connection.cancel()
    }
}
