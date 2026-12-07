import XCTest
import CryptoKit
@testable import QRRoundsCore

/// The encrypted backup: the file format, every way a file can be wrong, the store that never
/// overwrites a file it couldn't read, and the checks run on what is read back.
final class StationBackupTests: XCTestCase {
    private let clock = TestClock(Date(timeIntervalSince1970: 1_800_000_000))
    private let key = SymmetricKey(size: .bits256)
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("QRRoundsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A small station: two checkpoints, one guard, a few scans, a round.
    private func sampleBackup() throws -> StationBackup {
        let app = try TestStationApp(clock: clock)
        let gate = try app.controller.addCheckpoint(name: "Gate", zone: try TestSite.zone(radius: 30))
        let garage = try app.controller.addCheckpoint(name: "Garage")
        let guardOne = SoftwareSigner()
        let id = try app.pair(guardOne)
        try app.controller.startRound(checkpointIDs: [gate.id, garage.id], duration: 600)
        try app.scan(on: id, gate.id, signer: guardOne, counter: 1, at: TestSite.fix(metersNorth: 5, accuracy: 10))
        try app.scan(on: id, garage.id, signer: guardOne, counter: 2)
        return app.controller.backup
    }

    /// Encrypts `json` exactly as `BackupFile.seal` does, to test what is checked after decryption.
    private func sealRaw(_ json: Data) throws -> Data {
        let header = BackupFile.header
        let box = try AES.GCM.seal(json, using: key, nonce: AES.GCM.Nonce(), authenticating: header)
        return header + (try XCTUnwrap(box.combined))
    }

    /// The backup as a JSON object, to change one field.
    private func jsonObject(_ backup: StationBackup) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: try JSONEncoder().encode(backup)) as? [String: Any])
    }

    private func assertOpenFails(_ file: Data, _ expected: BackupError, file path: StaticString = #filePath,
                                 line: UInt = #line) {
        XCTAssertThrowsError(try BackupFile.open(file, key: key), file: path, line: line) {
            XCTAssertEqual($0 as? BackupError, expected, file: path, line: line)
        }
    }

    // MARK: File format

    func testSealAndOpen() throws {
        let backup = try sampleBackup()
        let file = try BackupFile.seal(backup, key: key)
        XCTAssertEqual(try BackupFile.open(file, key: key), backup)

        // The documented layout: label, version, nonce, ciphertext (as long as the JSON), tag.
        XCTAssertEqual(file.prefix(13), Data("QRR1-BACKUP\u{0}".utf8) + [1])
        XCTAssertEqual(file.count, 13 + 12 + (try JSONEncoder().encode(backup)).count + 16)
        // Nothing readable in the file: not the names, not the codes.
        for text in ["Gate", "Garage", "Guard One", "QRR1C."] {
            XCTAssertNil(file.range(of: Data(text.utf8)), text)
        }

        // A new random nonce every time: two saves of the same backup differ, and both open.
        let again = try BackupFile.seal(backup, key: key)
        XCTAssertNotEqual(file.subdata(in: 13..<25), again.subdata(in: 13..<25))
        XCTAssertEqual(try BackupFile.open(again, key: key), backup)
    }

    func testWrongKeyIsRefused() throws {
        let file = try BackupFile.seal(try sampleBackup(), key: key)
        XCTAssertThrowsError(try BackupFile.open(file, key: SymmetricKey(size: .bits256))) {
            XCTAssertEqual($0 as? BackupError, .cannotDecrypt)
        }
        XCTAssertThrowsError(try BackupFile.open(file, key: SymmetricKey(size: .bits128))) {
            XCTAssertEqual($0 as? BackupError, .badKey)
        }
        XCTAssertThrowsError(try BackupFile.seal(try sampleBackup(), key: SymmetricKey(size: .bits192))) {
            XCTAssertEqual($0 as? BackupError, .badKey)
        }
    }

    /// Any changed byte, anywhere, is refused: the header by its checks, the rest by the tag.
    func testEveryChangedByteIsRefused() throws {
        let file = try BackupFile.seal(try sampleBackup(), key: key)
        for index in 0..<file.count {
            var changed = file
            changed[index] ^= 0x01
            let expected: BackupError = index < 12 ? .notABackup : (index == 12 ? .unsupportedVersion : .cannotDecrypt)
            assertOpenFails(changed, expected)
        }
    }

    func testCutOrEmptyFileIsRefused() throws {
        let file = try BackupFile.seal(try sampleBackup(), key: key)
        assertOpenFails(Data(), .notABackup)
        assertOpenFails(file.prefix(13 + 12 + 15), .notABackup)
        assertOpenFails(file.prefix(13 + 12 + 16), .cannotDecrypt)
        assertOpenFails(file.dropLast(), .cannotDecrypt)
        assertOpenFails(file + [0], .cannotDecrypt)
    }

    /// The size is checked before anything is decrypted.
    func testTooLargeIsRefusedFirst() throws {
        let file = try BackupFile.seal(try sampleBackup(), key: key)
        XCTAssertThrowsError(try BackupFile.open(file, key: key, maxSize: file.count - 1)) {
            XCTAssertEqual($0 as? BackupError, .tooLarge)
        }
        XCTAssertNoThrow(try BackupFile.open(file, key: key, maxSize: file.count))
        XCTAssertEqual(BackupFile.maxFileSize, 256 * 1024 * 1024)
    }

    /// What is decrypted is still checked: the version, the checkpoints, the guards, the log.
    func testContentsAreCheckedAfterDecryption() throws {
        let backup = try sampleBackup()
        XCTAssertNoThrow(try BackupFile.open(try sealRaw(try JSONEncoder().encode(backup)), key: key))

        var object = try jsonObject(backup)
        object["version"] = 2
        assertOpenFails(try sealRaw(try JSONSerialization.data(withJSONObject: object)), .unsupportedVersion)

        assertOpenFails(try sealRaw(Data("{}".utf8)), .unreadableContents)
        assertOpenFails(try sealRaw(Data("not json".utf8)), .unreadableContents)

        // A checkpoint listed twice.
        object = try jsonObject(backup)
        var registry = try XCTUnwrap(object["checkpoints"] as? [String: Any])
        var checkpoints = try XCTUnwrap(registry["checkpoints"] as? [Any])
        checkpoints.append(checkpoints[0])
        registry["checkpoints"] = checkpoints
        object["checkpoints"] = registry
        assertOpenFails(try sealRaw(try JSONSerialization.data(withJSONObject: object)), .unreadableContents)

        // A log whose numbers go down.
        object = try jsonObject(backup)
        var log = try XCTUnwrap(object["log"] as? [String: Any])
        log["entries"] = Array((try XCTUnwrap(log["entries"] as? [Any])).reversed())
        object["log"] = log
        assertOpenFails(try sealRaw(try JSONSerialization.data(withJSONObject: object)), .unreadableContents)
    }

    // MARK: Store

    func testStoreSavesAndLoads() throws {
        let url = folder.appendingPathComponent("station.qrrbackup")
        var store = BackupStore(url: url, key: key)
        XCTAssertEqual(store.state, .notLoaded)
        XCTAssertThrowsError(try store.save(try sampleBackup())) {
            XCTAssertEqual($0 as? BackupError, .refusingToOverwrite, "never save before reading what is there")
        }
        XCTAssertNil(try store.load())
        XCTAssertEqual(store.state, .ready)

        let backup = try sampleBackup()
        try store.save(backup)
        var reopened = BackupStore(url: url, key: key)
        XCTAssertEqual(try reopened.load(), backup)
        try reopened.save(backup)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["station.qrrbackup"])
    }

    /// Fail secure: a file that can't be read is never overwritten. The supervisor can put it aside.
    func testUnreadableFileIsNeverOverwritten() throws {
        let url = folder.appendingPathComponent("station.qrrbackup")
        var original = BackupStore(url: url, key: key)
        _ = try original.load()
        try original.save(try sampleBackup())
        let bytes = try Data(contentsOf: url)

        // First another key, then the right key on a damaged file.
        for damage in [false, true] {
            if damage {
                var damaged = bytes
                damaged[damaged.count - 1] ^= 0x80
                try damaged.write(to: url)
            }
            var store = BackupStore(url: url, key: damage ? key : SymmetricKey(size: .bits256))
            XCTAssertThrowsError(try store.load()) {
                XCTAssertEqual($0 as? BackupError, .cannotDecrypt)
            }
            XCTAssertEqual(store.state, .unreadable(.cannotDecrypt))
            let onDisk = try Data(contentsOf: url)
            XCTAssertThrowsError(try store.save(StationBackup(checkpoints: CheckpointRegistry(), guards: PairedGuards(),
                                                              lastCounters: [:], log: StationLog(), round: nil))) {
                XCTAssertEqual($0 as? BackupError, .refusingToOverwrite)
            }
            XCTAssertEqual(try Data(contentsOf: url), onDisk)
        }

        var store = BackupStore(url: url, key: key)
        XCTAssertThrowsError(try store.load())
        let damaged = try Data(contentsOf: url)
        let aside = try store.setAsideUnreadableFile(now: clock.now)
        XCTAssertEqual(aside.lastPathComponent, "station-unreadable-1800000000.qrrbackup")
        XCTAssertEqual(try Data(contentsOf: aside), damaged, "kept, not deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        let fresh = try sampleBackup()
        try store.save(fresh)
        var reopened = BackupStore(url: url, key: key)
        XCTAssertEqual(try reopened.load(), fresh)
        XCTAssertThrowsError(try reopened.setAsideUnreadableFile(now: clock.now)) {
            XCTAssertEqual($0 as? BackupError, .refusingToOverwrite)
        }
    }

    func testStoreRefusesAFileThatIsNotABackup() throws {
        let url = folder.appendingPathComponent("station.qrrbackup")
        try Data("hello".utf8).write(to: url)
        var store = BackupStore(url: url, key: key)
        XCTAssertThrowsError(try store.load()) {
            XCTAssertEqual($0 as? BackupError, .notABackup)
        }
        XCTAssertEqual(try Data(contentsOf: url), Data("hello".utf8))
    }
}
