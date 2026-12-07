import Foundation

/// How messages travel on the network: a 4-byte big-endian length, then that many bytes.
///
/// Threat addressed (denial of service, slide 14): a frame bigger than 64 KiB is refused as soon as
/// its 4-byte length arrives, before any of its content is read or stored.
public enum Frame {
    /// Largest frame content accepted, in bytes (64 KiB). Real messages are a few KB at most.
    public static let maxPayloadSize = 64 * 1024
    static let headerSize = 4

    /// `payload` with its length in front. Every message this package builds is a few KB at most,
    /// far below `maxPayloadSize`.
    static func encode(_ payload: Data) -> Data {
        Data(bigEndian: UInt32(truncatingIfNeeded: payload.count)) + payload
    }
}

/// Collects the bytes received from the network and cuts them into frames.
///
/// It never holds more than one incomplete frame, so its memory stays below 64 KiB plus the last
/// bytes received.
public struct FrameDecoder: Sendable {
    private var buffer = Data()

    public init() {}

    /// Adds bytes received from the network and returns the frames now complete, in order.
    /// Throws `LinkError` as soon as a frame's header is too large or announces an empty frame: the
    /// connection must then be closed.
    public mutating func append(_ bytes: Data) throws -> [Data] {
        buffer.append(bytes)
        var frames: [Data] = []
        while let length = buffer.readBigEndian(UInt32.self) {
            guard length > 0 else {
                throw LinkError.malformedMessage
            }
            // Checked from the 4-byte header alone: the content of a huge frame is never waited for.
            guard Int(length) <= Frame.maxPayloadSize else {
                throw LinkError.frameTooLarge
            }
            let frameSize = Frame.headerSize + Int(length)
            guard buffer.count >= frameSize else {
                break
            }
            frames.append(Data(buffer.dropFirst(Frame.headerSize).prefix(Int(length))))
            buffer = Data(buffer.dropFirst(frameSize))
        }
        return frames
    }
}
