import XCTest
@testable import QRRoundsCore

/// Frames: a 4-byte big-endian length, then the content, 64 KiB at most.
final class FrameTests: XCTestCase {
    func testFrameRoundTrip() throws {
        let payload = Data("hello station".utf8)
        let framed = Frame.encode(payload)
        XCTAssertEqual(framed.prefix(4), Data([0, 0, 0, 13]))
        var decoder = FrameDecoder()
        XCTAssertEqual(try decoder.append(framed), [payload])
    }

    /// TCP can deliver a frame in any number of pieces.
    func testFrameArrivingByteByByte() throws {
        let payload = Data((0..<300).map { UInt8(truncatingIfNeeded: $0) })
        let framed = Frame.encode(payload)
        var decoder = FrameDecoder()
        for byte in framed.dropLast() {
            XCTAssertEqual(try decoder.append(Data([byte])), [])
        }
        XCTAssertEqual(try decoder.append(Data([framed[framed.count - 1]])), [payload])
    }

    /// Or several frames at once, with the start of the next one.
    func testSeveralFramesInOneChunk() throws {
        let first = Data("first".utf8), second = Data("second".utf8), third = Data("third".utf8)
        let thirdFramed = Frame.encode(third)
        var decoder = FrameDecoder()
        XCTAssertEqual(try decoder.append(Frame.encode(first) + Frame.encode(second) + thirdFramed.prefix(6)),
                       [first, second])
        XCTAssertEqual(try decoder.append(thirdFramed.dropFirst(6)), [third])
    }

    func testLargestFrameIsAccepted() throws {
        let payload = Data(repeating: 7, count: Frame.maxPayloadSize)
        var decoder = FrameDecoder()
        XCTAssertEqual(try decoder.append(Frame.encode(payload)), [payload])
    }

    /// Denial of service: 64 KiB + 1 is refused from the 4-byte header alone, before any content.
    func testOversizedFrameIsRefusedFromItsHeader() {
        for length in [UInt32(Frame.maxPayloadSize + 1), UInt32.max] {
            var decoder = FrameDecoder()
            XCTAssertThrowsError(try decoder.append(Data(bigEndian: length))) { error in
                XCTAssertEqual(error as? LinkError, .frameTooLarge)
            }
        }
    }

    func testEmptyFrameIsRefused() {
        var decoder = FrameDecoder()
        XCTAssertThrowsError(try decoder.append(Data([0, 0, 0, 0]))) { error in
            XCTAssertEqual(error as? LinkError, .malformedMessage)
        }
    }

    func testBigEndianHelpers() {
        XCTAssertEqual(Data(bigEndian: UInt64(0x0102_0304_0506_0708)), Data([1, 2, 3, 4, 5, 6, 7, 8]))
        XCTAssertEqual(Data([1, 2, 3, 4, 5, 6, 7, 8, 9]).readBigEndian(UInt64.self), 0x0102_0304_0506_0708)
        XCTAssertNil(Data([1, 2, 3]).readBigEndian(UInt32.self))
        // A slice that doesn't start at index 0 reads the same.
        XCTAssertEqual(Data([9, 0, 0, 1, 0]).dropFirst().readBigEndian(UInt32.self), 256)
    }
}
