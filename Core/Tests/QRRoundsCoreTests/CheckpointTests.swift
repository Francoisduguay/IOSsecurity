import XCTest
import QRRoundsCore

/// The rules every checkpoint follows, whether the station creates it or a QR code carries it.
final class CheckpointTests: XCTestCase {
    private let serial = "0123456789abcdef"

    private func makeCheckpoint(id: String = "CP-1", name: String = "Main entrance", serial: String? = nil,
                                zone: CheckpointZone? = nil) throws -> Checkpoint {
        try Checkpoint(id: id, name: name, serial: serial ?? self.serial, zone: zone)
    }

    private func assertRefused<T>(_ expression: @autoclosure () throws -> T, _ expected: CheckpointError,
                                  _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try expression(), message, file: file, line: line) { error in
            XCTAssertEqual(error as? CheckpointError, expected, message, file: file, line: line)
        }
    }

    // MARK: Accepted

    func testValidCheckpointKeepsItsFields() throws {
        let zone = try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 30)
        let checkpoint = try makeCheckpoint(zone: zone)
        XCTAssertEqual(checkpoint.id, "CP-1")
        XCTAssertEqual(checkpoint.name, "Main entrance")
        XCTAssertEqual(checkpoint.serial, serial)
        XCTAssertEqual(checkpoint.zone, zone)
        XCTAssertNil(try makeCheckpoint().zone)
    }

    /// 8 random bytes in hex: 16 lowercase hex characters, never the same twice.
    func testNewSerialsAreRandomAndWellFormed() throws {
        let serials = (0..<200).map { _ in Checkpoint.newSerial() }
        XCTAssertEqual(Set(serials).count, serials.count, "Serials must not repeat")
        for serial in serials {
            XCTAssertEqual(serial.count, 16)
            XCTAssertNoThrow(try makeCheckpoint(serial: serial))
        }
    }

    // MARK: IDs

    func testIDRules() {
        XCTAssertNoThrow(try makeCheckpoint(id: "A"))
        XCTAssertNoThrow(try makeCheckpoint(id: "cp_09-Z"))
        XCTAssertNoThrow(try makeCheckpoint(id: String(repeating: "x", count: 32)))
        for id in ["", String(repeating: "x", count: 33), "CP 1", "CP-é", "CP/1", "CP\n1", "CP.1"] {
            assertRefused(try makeCheckpoint(id: id), .invalidID, id.debugDescription)
        }
    }

    // MARK: Names

    func testNameLengthBoundaries() {
        XCTAssertNoThrow(try makeCheckpoint(name: "A"))
        XCTAssertNoThrow(try makeCheckpoint(name: String(repeating: "a", count: 60)))
        // 60 accented characters are 120 bytes: characters are counted, not bytes.
        XCTAssertNoThrow(try makeCheckpoint(name: String(repeating: "é", count: 60)))
        assertRefused(try makeCheckpoint(name: ""), .nameLength)
        assertRefused(try makeCheckpoint(name: String(repeating: "a", count: 61)), .nameLength)
    }

    /// A name made only of spaces is empty in the round log.
    func testBlankNameIsRefused() {
        for name in [" ", "    ", "\u{00A0}\u{00A0}", "\u{3000}"] {
            assertRefused(try makeCheckpoint(name: name), .nameLength, name.debugDescription)
        }
    }

    /// One visible character with hundreds of accents: 1 character, but far too many bytes.
    func testHugeCombiningSequenceIsRefused() {
        let name = "a" + String(repeating: "\u{0301}", count: 150)
        XCTAssertEqual(name.count, 1)
        assertRefused(try makeCheckpoint(name: name), .nameLength)
    }

    /// Newlines, tabs, NUL, DEL and C1 controls could forge extra lines in the round log.
    func testControlCharactersAreRefused() {
        for name in ["Gate\n2", "Gate\r2", "Gate\t2", "Gate\u{0}2", "Gate\u{7F}2", "Gate\u{85}2", "Gate\u{1B}[31m"] {
            assertRefused(try makeCheckpoint(name: name), .nameCharacters, name.debugDescription)
        }
    }

    /// Spoofing: invisible characters (right-to-left override, zero-width space, byte order mark,
    /// line and paragraph separators) can make one name look like another.
    func testInvisibleCharactersAreRefused() {
        for name in ["Gate\u{202E}2", "Ga\u{200B}te", "\u{FEFF}Gate", "Gate\u{2028}2", "Gate\u{2029}2"] {
            assertRefused(try makeCheckpoint(name: name), .nameCharacters, name.debugDescription)
        }
    }

    func testAccentsPunctuationAndEmojiAreAccepted() {
        for name in ["Entrée nord", "Parking B-2 (level -1)", "Gate 🚪", "Quai n°3 / sortie"] {
            XCTAssertNoThrow(try makeCheckpoint(name: name), name)
        }
    }

    // MARK: Serials

    func testSerialRules() {
        for serial in ["0123456789abcde", "0123456789abcdef0", "0123456789ABCDEF", "0123456789abcdeg",
                       "", "0123456789abcdé", "0123456789abcd f"] {
            assertRefused(try makeCheckpoint(serial: serial), .invalidSerial, serial.debugDescription)
        }
    }

    // MARK: Zones

    func testZoneRadiusBoundaries() {
        XCTAssertNoThrow(try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 5))
        XCTAssertNoThrow(try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: 5_000))
        for radius in [4.999, 5_000.001, 0, -10, .nan, .infinity] {
            assertRefused(try CheckpointZone(latitude: 45.0, longitude: 5.0, radiusMeters: radius), .zoneRadius,
                          "\(radius)")
        }
    }

    func testZoneCenterMustExistOnEarth() {
        for (latitude, longitude) in [(90.0, 180.0), (-90.0, -180.0), (0.0, 0.0)] {
            XCTAssertNoThrow(try CheckpointZone(latitude: latitude, longitude: longitude, radiusMeters: 50))
        }
        for (latitude, longitude) in [(90.0001, 5.0), (-90.0001, 5.0), (45.0, 180.0001), (45.0, -180.0001),
                                      (.nan, 5.0), (45.0, .nan), (.infinity, 5.0)] {
            assertRefused(try CheckpointZone(latitude: latitude, longitude: longitude, radiusMeters: 50), .zoneCenter,
                          "\(latitude), \(longitude)")
        }
    }

    /// The station's form: a point or a comma, then the same checks as `init`.
    func testTypedZone() throws {
        let zone = try CheckpointZone(latitudeText: " 48.8566 ", longitudeText: "2,3522", radiusText: "50")
        XCTAssertEqual(zone, try CheckpointZone(latitude: 48.8566, longitude: 2.3522, radiusMeters: 50))
        XCTAssertEqual(try CheckpointZone(latitudeText: "-33,5", longitudeText: "+151", radiusText: "5000").latitude,
                       -33.5)
        for text in ["", " ", "abc", "1e2", "nan", "inf", "-inf", "0x10", "1.2.3", "1,2,3", "1.", ".5", "-", "+-1",
                     "1 000", "١٢", "48°51'", String(repeating: "1", count: 21)] {
            assertRefused(try CheckpointZone(latitudeText: text, longitudeText: "2", radiusText: "50"), .zoneNotANumber,
                          text.debugDescription)
            assertRefused(try CheckpointZone(latitudeText: "45", longitudeText: text, radiusText: "50"),
                          .zoneNotANumber, text.debugDescription)
            assertRefused(try CheckpointZone(latitudeText: "45", longitudeText: "2", radiusText: text), .zoneNotANumber,
                          text.debugDescription)
        }
        // A number, but out of range: the same errors as `init`.
        assertRefused(try CheckpointZone(latitudeText: "91", longitudeText: "2", radiusText: "50"), .zoneCenter)
        assertRefused(try CheckpointZone(latitudeText: "45", longitudeText: "2", radiusText: "4,9"), .zoneRadius)
        // 20 characters at most.
        let longest = "45." + String(repeating: "0", count: 17)
        XCTAssertEqual(try CheckpointZone(latitudeText: longest, longitudeText: "2", radiusText: "50").latitude, 45)
        assertRefused(try CheckpointZone(latitudeText: longest + "0", longitudeText: "2", radiusText: "50"),
                      .zoneNotANumber)
    }

    // MARK: Decoding runs the same checks

    /// JSON is how a checkpoint arrives in a QR code: it goes through the same rules as `init`.
    func testDecodingRunsTheSameChecks() throws {
        func decode(_ json: String) throws -> Checkpoint {
            try JSONDecoder().decode(Checkpoint.self, from: Data(json.utf8))
        }
        let valid = #"{"id":"CP-1","name":"Main entrance","serial":"0123456789abcdef","#
            + #""zone":{"latitude":45,"longitude":5,"radiusMeters":30}}"#
        let checkpoint = try decode(valid)
        XCTAssertEqual(checkpoint.zone?.radiusMeters, 30)

        assertRefused(try decode(#"{"id":"","name":"Main entrance","serial":"0123456789abcdef"}"#), .invalidID)
        assertRefused(try decode(#"{"id":"CP-1","name":"Gate\n2","serial":"0123456789abcdef"}"#), .nameCharacters)
        assertRefused(try decode(#"{"id":"CP-1","name":"Main entrance","serial":"0123"}"#), .invalidSerial)
        assertRefused(try decode(#"{"id":"CP-1","name":"Main entrance","serial":"0123456789abcdef","#
                                 + #""zone":{"latitude":45,"longitude":5,"radiusMeters":1}}"#), .zoneRadius)
        assertRefused(try decode(#"{"id":"CP-1","name":"Main entrance","serial":"0123456789abcdef","#
                                 + #""zone":{"latitude":95,"longitude":5,"radiusMeters":30}}"#), .zoneCenter)
    }

    func testEveryErrorHasASentence() {
        let errors: [CheckpointError] = [.invalidID, .nameLength, .nameCharacters, .invalidSerial, .zoneCenter,
                                         .zoneRadius, .zoneNotANumber]
        for error in errors {
            XCTAssertTrue(error.description.hasSuffix("."), "\(error)")
        }
    }
}
