import Foundation

/// Why a connection between a phone and the station was closed. Any of these closes the connection
/// at once (fail secure): a suspicious session is never "repaired".
public enum LinkError: Error, Equatable, Sendable, CustomStringConvertible {
    // Frames
    /// A frame announced more than 64 KiB.
    case frameTooLarge
    /// An empty frame, an unreadable message, or a field of the wrong size.
    case malformedMessage

    /// One sentence for the screen and the station's log.
    public var description: String {
        switch self {
        case .frameTooLarge:
            return "Refused: a message was larger than 64 KiB."
        case .malformedMessage:
            return "Refused: a message was unreadable, or had a field of the wrong size."
        }
    }
}
