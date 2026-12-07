import Foundation

/// Why a connection between a phone and the station was closed. Any of these closes the connection
/// at once (fail secure): a suspicious session is never "repaired".
public enum LinkError: Error, Equatable, Sendable, CustomStringConvertible {
    // Frames
    /// A frame announced more than 64 KiB.
    case frameTooLarge
    /// An empty frame, an unreadable message, or a field of the wrong size.
    case malformedMessage

    // Pairing
    /// The pairing proof matches no code the station showed.
    case wrongPairingCode
    /// The pairing code's 5 minutes were over.
    case pairingCodeExpired
    /// The pairing code was already used by an earlier attempt.
    case pairingCodeUsed

    /// One sentence for the screen and the station's log.
    public var description: String {
        switch self {
        case .frameTooLarge:
            return "Refused: a message was larger than 64 KiB."
        case .malformedMessage:
            return "Refused: a message was unreadable, or had a field of the wrong size."
        case .wrongPairingCode:
            return "Refused: the phone did not prove that it scanned the pairing code shown on the station."
        case .pairingCodeExpired:
            return "Refused: the pairing code had expired (5 minutes). Show a new one."
        case .pairingCodeUsed:
            return "Refused: the pairing code was already used (a code works once). Show a new one."
        }
    }
}
