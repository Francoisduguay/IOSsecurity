import Foundation

/// Why a connection between a phone and the station was closed. Any of these closes the connection
/// at once (fail secure): a suspicious session is never "repaired".
public enum LinkError: Error, Equatable, Sendable, CaseIterable, CustomStringConvertible {
    // Frames
    /// A frame announced more than 64 KiB.
    case frameTooLarge
    /// An empty frame, an unreadable message, or a field of the wrong size.
    case malformedMessage

    // Handshake
    /// The other side speaks another protocol version.
    case unsupportedVersion
    /// A hello message of the wrong size or type, or with an invalid key.
    case malformedHandshake
    /// A hello or a station message whose time is more than 2 minutes away from our clock.
    case staleTimestamp
    /// The connection was not set up within 10 seconds.
    case handshakeTimeout
    /// The station's handshake signature doesn't match the key pinned at pairing.
    case badStationSignature
    /// The guard's handshake signature doesn't match its key (or covers another challenge).
    case badGuardSignature
    /// Phone side: the guard's key could not sign (in the app: Face ID cancelled or failed).
    case guardSigningFailed
    /// A phone that isn't paired tried to connect without pairing.
    case unknownPhone
    /// A phone that is already paired tried to pair again.
    case alreadyPaired

    // Channel
    /// A message number already received: the same message sent again.
    case replayedMessage
    /// A message number further than the next one: a message was dropped or reordered.
    case missingMessage
    /// A message that doesn't decrypt: changed in transit, or made for another connection.
    case tamperedMessage
    /// A station message whose signature doesn't match the station's key.
    case badMessageSignature
    /// A message that is valid, but not at this point of the conversation.
    case unexpectedMessage
    /// The 64-bit message number would wrap around (not reachable in practice).
    case messageLimit

    // Pairing
    /// The pairing proof matches no code the station showed.
    case wrongPairingCode
    /// The pairing code's 5 minutes were over.
    case pairingCodeExpired
    /// The pairing code was already used by an earlier attempt.
    case pairingCodeUsed
    /// The supervisor pressed Reject.
    case pairingRejected
    /// The supervisor closed the pairing screen: its code stopped working.
    case pairingClosed
    /// The supervisor did not approve the pairing within 2 minutes.
    case approvalTimeout

    // Station
    /// The station already has its maximum number of connections open.
    case tooManyConnections
    /// The same phone opened a newer connection.
    case replacedByNewConnection
    /// The supervisor revoked this phone.
    case guardRevoked
    /// The other side closed the connection, or the network was lost.
    case connectionLost

    /// One sentence for the screen and the station's log.
    public var description: String {
        switch self {
        case .frameTooLarge:
            return "Refused: a message was larger than 64 KiB."
        case .malformedMessage:
            return "Refused: a message was unreadable, or had a field of the wrong size."
        case .unsupportedVersion:
            return "Refused: the other side speaks another version of the protocol."
        case .malformedHandshake:
            return "Refused: the connection did not start with a valid hello message."
        case .staleTimestamp:
            return "Refused: a message's time is more than 2 minutes away from this device's clock."
        case .handshakeTimeout:
            return "Closed: the connection was not set up within 10 seconds."
        case .badStationSignature:
            return "Refused: the station's signature is wrong. This may be a fake Mac or a man-in-the-middle."
        case .badGuardSignature:
            return "Refused: the guard's signature is wrong, or was made for another connection."
        case .guardSigningFailed:
            return "Cancelled: the guard did not confirm (Face ID), so nothing was sent."
        case .unknownPhone:
            return "Refused: this phone is not paired with the station."
        case .alreadyPaired:
            return "Refused: this phone is already paired with the station; it can connect without pairing."
        case .replayedMessage:
            return "Refused: a message was received twice (replay)."
        case .missingMessage:
            return "Refused: a message is missing or out of order."
        case .tamperedMessage:
            return "Refused: a message was changed in transit, or encrypted for another connection."
        case .badMessageSignature:
            return "Refused: a message was not signed by the station."
        case .unexpectedMessage:
            return "Refused: a message arrived at the wrong time."
        case .messageLimit:
            return "Closed: the connection reached its message limit. Connect again."
        case .wrongPairingCode:
            return "Refused: the phone did not prove that it scanned the pairing code shown on the station."
        case .pairingCodeExpired:
            return "Refused: the pairing code had expired (5 minutes). Show a new one."
        case .pairingCodeUsed:
            return "Refused: the pairing code was already used (a code works once). Show a new one."
        case .pairingRejected:
            return "The supervisor rejected the pairing."
        case .pairingClosed:
            return "Refused: the station's pairing screen was closed, so its code no longer works. Show a new one."
        case .approvalTimeout:
            return "Closed: the supervisor did not approve the pairing within 2 minutes."
        case .tooManyConnections:
            return "Refused: the station has too many connections open."
        case .replacedByNewConnection:
            return "Closed: the same phone connected again."
        case .guardRevoked:
            return "Closed: the supervisor revoked this phone."
        case .connectionLost:
            return "The connection was closed by the other side, or the network was lost."
        }
    }
}
