import XCTest
import CryptoKit
import QRRoundsCore

/// Station side: adding, regenerating and deleting checkpoints, and printing their codes.
final class CheckpointRegistryTests: XCTestCase {
    private let stationKey = P256.Signing.PrivateKey()

    func testAddGivesNewIDsAndSerials() throws {
        var registry = CheckpointRegistry()
        let zone = try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 40)
        let entrance = try registry.add(name: "Main entrance")
        let gate = try registry.add(name: "Back gate", zone: zone)

        XCTAssertEqual(entrance.id, "CP-1")
        XCTAssertEqual(gate.id, "CP-2")
        XCTAssertEqual(gate.zone, zone)
        XCTAssertNil(entrance.zone)
        XCTAssertNotEqual(entrance.serial, gate.serial)
        XCTAssertEqual(registry.checkpoints, [entrance, gate])
        XCTAssertEqual(registry.checkpoint(id: "CP-2"), gate)
        XCTAssertNil(registry.checkpoint(id: "CP-3"))
    }

    /// The name rules apply, and a refused checkpoint leaves the registry as it was.
    func testInvalidNameIsRefusedAndNothingIsAdded() throws {
        var registry = CheckpointRegistry()
        try registry.add(name: "Main entrance")
        let before = registry
        XCTAssertThrowsError(try registry.add(name: "Gate\n2")) { error in
            XCTAssertEqual(error as? CheckpointError, .nameCharacters)
        }
        XCTAssertThrowsError(try registry.add(name: "")) { error in
            XCTAssertEqual(error as? CheckpointError, .nameLength)
        }
        XCTAssertEqual(registry, before)
        XCTAssertEqual(try registry.add(name: "Back gate").id, "CP-2")
    }

    /// Regenerating keeps the ID, name and zone, and gives a new serial.
    func testRegenerateGivesANewSerial() throws {
        var registry = CheckpointRegistry()
        let zone = try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 40)
        let old = try registry.add(name: "Back gate", zone: zone)
        let renewed = try registry.regenerate(id: old.id)

        XCTAssertEqual(renewed.id, old.id)
        XCTAssertEqual(renewed.name, old.name)
        XCTAssertEqual(renewed.zone, old.zone)
        XCTAssertNotEqual(renewed.serial, old.serial)
        XCTAssertEqual(registry.checkpoint(id: old.id), renewed)
        XCTAssertEqual(registry.checkpoints.count, 1)
    }

    func testRemoveDeletesTheCheckpoint() throws {
        var registry = CheckpointRegistry()
        let entrance = try registry.add(name: "Main entrance")
        let gate = try registry.add(name: "Back gate")
        try registry.remove(id: entrance.id)
        XCTAssertNil(registry.checkpoint(id: entrance.id))
        XCTAssertEqual(registry.checkpoints, [gate])
    }

    /// An ID is never given out twice, even after a delete: the round log can't mix two checkpoints.
    func testIDsAreNeverReused() throws {
        var registry = CheckpointRegistry()
        try registry.add(name: "Main entrance")
        let gate = try registry.add(name: "Back gate")
        try registry.remove(id: gate.id)
        XCTAssertEqual(try registry.add(name: "Roof access").id, "CP-3")
    }

    func testUnknownIDIsRefused() throws {
        var registry = CheckpointRegistry()
        try registry.add(name: "Main entrance")
        XCTAssertThrowsError(try registry.regenerate(id: "CP-9")) { error in
            XCTAssertEqual(error as? CheckpointRegistryError, .unknownCheckpoint)
        }
        XCTAssertThrowsError(try registry.remove(id: "CP-9")) { error in
            XCTAssertEqual(error as? CheckpointRegistryError, .unknownCheckpoint)
        }
        XCTAssertThrowsError(try registry.code(for: "CP-9", signingKey: stationKey)) { error in
            XCTAssertEqual(error as? CheckpointRegistryError, .unknownCheckpoint)
        }
    }

    /// The printed code holds the current checkpoint, signed by the station.
    func testCodeHoldsTheCurrentCheckpoint() throws {
        var registry = CheckpointRegistry()
        let zone = try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 40)
        let gate = try registry.add(name: "Back gate", zone: zone)
        let firstCode = try registry.code(for: gate.id, signingKey: stationKey)
        XCTAssertEqual(try CheckpointCode.verify(firstCode, stationKey: stationKey.publicKey), gate)

        let renewed = try registry.regenerate(id: gate.id)
        let secondCode = try registry.code(for: gate.id, signingKey: stationKey)
        XCTAssertNotEqual(secondCode, firstCode)
        XCTAssertEqual(try CheckpointCode.verify(secondCode, stationKey: stationKey.publicKey), renewed)
        // The old code is still validly signed: only the registry (ScanVerifier check 5) can refuse it.
        XCTAssertEqual(try CheckpointCode.verify(firstCode, stationKey: stationKey.publicKey).serial, gate.serial)
    }

    func testErrorHasASentence() {
        XCTAssertTrue(CheckpointRegistryError.unknownCheckpoint.description.hasSuffix("."))
    }
}
