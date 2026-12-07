import Foundation
import Network
import os
import QRRoundsCore

/// The station's network side: an `NWListener` that advertises the Bonjour service `_qrrounds._tcp`,
/// with peer-to-peer Wi-Fi turned on (so a phone can reach the Mac even when the Wi-Fi blocks devices
/// from talking to each other), and one `NWConnection` per phone.
///
/// It only moves bytes. Every byte received goes to `StationController` (Core), which decides what to
/// send and when to close: limits, handshakes, encryption and checks all live in Core, with tests.
///
/// The listener and the connections run on the main queue, so their handlers are on the main actor
/// (`MainActor.assumeIsolated` checks it).
@MainActor
final class StationServer {
    enum Event {
        case opened(ConnectionID)
        case received(Data, ConnectionID)
        /// The connection ended: the phone left, the network failed, or the station closed it.
        case closed(ConnectionID)
        case status(String)
    }

    /// Bytes read at most per receive. Frames are 64 KiB at most, and Core checks every header.
    private static let receiveSize = 65_536
    /// How long a connection the station closes may take to send its last bytes before it is cut.
    private static let closeGraceNanoseconds: UInt64 = 2_000_000_000

    var onEvent: ((Event) -> Void)?
    private var listener: NWListener?
    private var connections: [ConnectionID: NWConnection] = [:]
    /// Connections the station closed, still sending their last bytes.
    private var closing: [ConnectionID: NWConnection] = [:]
    private var nextID: ConnectionID = 1
    private let logger = Logger(subsystem: "QRRoundsStation", category: "network")

    /// Starts listening on any free port and advertises `serviceName`.
    func start(serviceName: String) throws {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let listener = try NWListener(using: parameters)
        listener.service = NWListener.Service(name: serviceName, type: "_qrrounds._tcp")
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                self?.listenerChanged(state)
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.accept(connection)
            }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for id in Array(connections.keys) {
            close(id)
        }
    }

    /// Does what `StationController` returned.
    func execute(_ commands: [NetworkCommand]) {
        for command in commands {
            switch command {
            case let .send(bytes, to: id):
                connections[id]?.send(content: bytes, completion: .contentProcessed { [weak self] error in
                    guard error != nil else {
                        return
                    }
                    MainActor.assumeIsolated {
                        self?.close(id)
                    }
                })
            case let .close(id):
                close(id, flush: true)
            }
        }
    }

    // MARK: Handlers

    private func listenerChanged(_ state: NWListener.State) {
        switch state {
        case .ready:
            onEvent?(.status("Listening: Bonjour service _qrrounds._tcp, peer-to-peer Wi-Fi on."))
        case .waiting:
            onEvent?(.status("Waiting for a network…"))
        case .failed(let error):
            logger.error("Listener failed: \(error.localizedDescription, privacy: .private)")
            onEvent?(.status("The listener stopped (\(error.localizedDescription)). Quit and open the app again."))
            stop()
        case .cancelled:
            onEvent?(.status("Not listening."))
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = nextID
        nextID += 1
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                self?.connectionChanged(id, state)
            }
        }
        // Core decides first: over the connection limit, the connection is closed before it starts.
        onEvent?(.opened(id))
        if connections[id] != nil {
            connection.start(queue: .main)
        }
    }

    private func connectionChanged(_ id: ConnectionID, _ state: NWConnection.State) {
        switch state {
        case .ready:
            receive(on: id)
        case .waiting, .failed, .cancelled:
            // Fail secure: a connection that can't go on is closed; the phone connects again with a
            // new handshake.
            close(id)
        default:
            break
        }
    }

    private func receive(on id: ConnectionID) {
        connections[id]?.receive(minimumIncompleteLength: 1, maximumLength: Self.receiveSize) {
            [weak self] data, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self, self.connections[id] != nil else {
                    return
                }
                if let data, !data.isEmpty {
                    self.onEvent?(.received(data, id))
                }
                if isComplete || error != nil {
                    self.close(id)
                } else if self.connections[id] != nil {
                    self.receive(on: id)
                }
            }
        }
    }

    /// Closes a connection and tells the controller. With `flush`, the bytes already queued go out
    /// first (for example "pairing rejected"); a phone that doesn't read them is cut after 2 seconds.
    private func close(_ id: ConnectionID, flush: Bool = false) {
        guard let connection = connections.removeValue(forKey: id) else {
            return
        }
        onEvent?(.closed(id))
        // A connection refused before it started (over the limit) has nothing to send.
        if case .setup = connection.state {
            connection.cancel()
            return
        }
        guard flush else {
            connection.cancel()
            return
        }
        closing[id] = connection
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
                            MainActor.assumeIsolated {
                                self?.finishClosing(id, force: false)
                            }
                        })
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.closeGraceNanoseconds)
            self?.finishClosing(id, force: true)
        }
    }

    private func finishClosing(_ id: ConnectionID, force: Bool) {
        guard let connection = closing.removeValue(forKey: id) else {
            return
        }
        if force {
            connection.forceCancel()
        } else {
            connection.cancel()
        }
    }
}
