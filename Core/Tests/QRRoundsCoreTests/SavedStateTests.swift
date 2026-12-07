import XCTest
import CryptoKit
@testable import QRRoundsCore

/// Checkpoints and paired guards as the station saves them: read back, they are checked again.
final class SavedStateTests: XCTestCase {

    func testRegistryIsCheckedWhenReadBack() throws {
        var registry = CheckpointRegistry()
        try registry.add(name: "Gate")
        try registry.add(name: "Garage")
        try registry.add(name: "Roof")
        try registry.remove(id: "CP-3")
        var decoded = try JSONDecoder().decode(CheckpointRegistry.self, from: try JSONEncoder().encode(registry))
        XCTAssertEqual(decoded, registry)
        // The counter came back too: a deleted checkpoint's ID is never given again.
        XCTAssertEqual(try decoded.add(name: "Cellar").id, "CP-4")

        let gate = try XCTUnwrap(registry.checkpoint(id: "CP-1"))
        let gateJSON = String(decoding: try JSONEncoder().encode(gate), as: UTF8.self)
        func decode(_ checkpoints: [String], lastNumber: Int) -> Error? {
            let json = "{\"checkpoints\":[\(checkpoints.joined(separator: ","))],\"lastNumber\":\(lastNumber)}"
            do {
                _ = try JSONDecoder().decode(CheckpointRegistry.self, from: Data(json.utf8))
                return nil
            } catch {
                return error
            }
        }
        XCTAssertNil(decode([gateJSON], lastNumber: 1))
        XCTAssertNotNil(decode([gateJSON, gateJSON], lastNumber: 1), "the same ID twice")
        XCTAssertNotNil(decode([gateJSON], lastNumber: 0), "the counter is behind CP-1")
        XCTAssertNotNil(decode([], lastNumber: -1))
        XCTAssertNotNil(decode([gateJSON.replacingOccurrences(of: gate.serial, with: "XYZ")], lastNumber: 1))
        XCTAssertNil(decode([], lastNumber: 7))
    }

    func testGuardsAreCheckedWhenReadBack() throws {
        var guards = PairedGuards()
        let key = P256.Signing.PrivateKey().publicKey
        try guards.add(try GuardRecord(name: "Guard One", publicKey: key))
        try guards.add(try GuardRecord(name: "Guard Two", publicKey: P256.Signing.PrivateKey().publicKey))
        let decoded = try JSONDecoder().decode(PairedGuards.self, from: try JSONEncoder().encode(guards))
        XCTAssertEqual(decoded, guards)
        XCTAssertEqual(decoded.all.first?.publicKey.x963Representation, key.x963Representation)

        func decode(name: String, key: Data) -> Error? {
            let json = "[{\"name\":\"\(name)\",\"publicKey\":\"\(key.base64EncodedString())\"}]"
            do {
                _ = try JSONDecoder().decode(PairedGuards.self, from: Data(json.utf8))
                return nil
            } catch {
                return error
            }
        }
        let keyBytes = key.x963Representation
        XCTAssertNil(decode(name: "Guard One", key: keyBytes))
        XCTAssertNotNil(decode(name: "", key: keyBytes))
        XCTAssertNotNil(decode(name: "Guard\\u0007One", key: keyBytes), "a control character")
        XCTAssertNotNil(decode(name: "Guard One", key: keyBytes.prefix(64)))
        var offCurve = keyBytes
        offCurve[64] ^= 1
        XCTAssertNotNil(decode(name: "Guard One", key: offCurve), "not a point on the curve")
        let twice = "[{\"name\":\"A\",\"publicKey\":\"\(keyBytes.base64EncodedString())\"},"
            + "{\"name\":\"B\",\"publicKey\":\"\(keyBytes.base64EncodedString())\"}]"
        XCTAssertThrowsError(try JSONDecoder().decode(PairedGuards.self, from: Data(twice.utf8)), "one key twice")
    }

    func testRenamingAGuard() throws {
        var guards = PairedGuards()
        let key = P256.Signing.PrivateKey().publicKey
        try guards.add(try GuardRecord(name: "Guard One", publicKey: key))
        let renamed = try guards.rename(id: key.x963Representation, to: "Guard 1")
        XCTAssertEqual(renamed.name, "Guard 1")
        XCTAssertEqual(guards.all, [renamed])
        XCTAssertThrowsError(try guards.rename(id: key.x963Representation, to: String(repeating: "x", count: 61))) {
            XCTAssertEqual($0 as? PairedGuardsError, .invalidName)
        }
        XCTAssertThrowsError(try guards.rename(id: Data(count: 65), to: "Guard 2")) {
            XCTAssertEqual($0 as? PairedGuardsError, .unknownGuard)
        }
        XCTAssertEqual(guards.all.map(\.name), ["Guard 1"])
    }
}
