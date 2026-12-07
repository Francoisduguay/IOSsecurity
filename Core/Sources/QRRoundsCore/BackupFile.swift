import Foundation
import CryptoKit

/// The backup file: AES-256-GCM, with a key that never leaves the Mac's Keychain.
///
/// Format: `"QRR1-BACKUP\0"` (12 bytes) | format version (1 byte) | nonce (12) | ciphertext | tag (16).
/// - The first 13 bytes (the header) are not secret: they are the additional authenticated data,
///   so changing them makes decryption fail.
/// - A new random 96-bit nonce for every save (NIST SP 800-38D, section 8.2.2): with random nonces,
///   one key may encrypt up to 2^32 files. Saving once a second, that is more than 100 years.
/// - The tag authenticates everything: a changed, cut or swapped byte anywhere is refused.
///
/// Threat addressed (STRIDE, tampering and information disclosure): someone who copies or edits the
/// file (another user of the Mac, a backup disk, malware without Keychain access) can neither read
/// the log nor change it without the station noticing.
public enum BackupFile {
    static let magic = Data("QRR1-BACKUP\u{0}".utf8)
    static let formatVersion: UInt8 = 1
    static var header: Data { magic + [formatVersion] }
    static let nonceSize = 12
    static let tagSize = 16
    /// Bigger files are refused before being read. The log of a busy station for 60 days is far smaller.
    public static let maxFileSize = 256 * 1024 * 1024

    /// Encrypts a backup with `key` (256 bits). Throws `BackupError`.
    public static func seal(_ backup: StationBackup, key: SymmetricKey) throws -> Data {
        guard key.bitCount == 256 else {
            throw BackupError.badKey
        }
        let plaintext: Data
        let box: AES.GCM.SealedBox
        do {
            plaintext = try JSONEncoder().encode(backup)
            box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(), authenticating: header)
        } catch {
            throw BackupError.cannotEncrypt
        }
        // `combined` is nil only for a nonce that is not 12 bytes, and this one always is.
        guard let combined = box.combined else {
            throw BackupError.cannotEncrypt
        }
        return header + combined
    }

    /// Decrypts and reads a backup file. Cheap checks first: size, label, version; then the
    /// decryption, which checks the tag; then the contents. Throws `BackupError`.
    public static func open(_ file: Data, key: SymmetricKey, maxSize: Int = maxFileSize) throws -> StationBackup {
        guard file.count <= maxSize else {
            throw BackupError.tooLarge
        }
        guard key.bitCount == 256 else {
            throw BackupError.badKey
        }
        let bytes = Data(file)
        guard bytes.count >= header.count + nonceSize + tagSize, bytes.prefix(magic.count) == magic else {
            throw BackupError.notABackup
        }
        guard bytes[magic.count] == formatVersion else {
            throw BackupError.unsupportedVersion
        }
        let plaintext: Data
        do {
            let box = try AES.GCM.SealedBox(combined: Data(bytes.dropFirst(header.count)))
            plaintext = try AES.GCM.open(box, using: key, authenticating: header)
        } catch {
            throw BackupError.cannotDecrypt
        }
        // The version first, to say why a backup from another version of the app is refused.
        guard let version = try? JSONDecoder().decode(VersionField.self, from: plaintext).version else {
            throw BackupError.unreadableContents
        }
        guard version == StationBackup.currentVersion else {
            throw BackupError.unsupportedVersion
        }
        do {
            return try JSONDecoder().decode(StationBackup.self, from: plaintext)
        } catch {
            throw BackupError.unreadableContents
        }
    }

    private struct VersionField: Decodable {
        let version: Int
    }
}

/// The backup file on disk. Fail secure: a file that exists but can't be read is never
/// overwritten. Every save after a failed load is refused, until the supervisor puts the file aside.
public struct BackupStore {
    public enum State: Equatable {
        /// `load()` was not called yet: saving is refused, so a file is never overwritten unread.
        case notLoaded
        case ready
        /// The file exists but could not be read: saving is refused.
        case unreadable(BackupError)
    }

    public let url: URL
    private let key: SymmetricKey
    public private(set) var state = State.notLoaded

    public init(url: URL, key: SymmetricKey) {
        self.url = url
        self.key = key
    }

    /// Reads the backup, or returns nil if there is no file yet (first launch). Throws `BackupError`.
    public mutating func load() throws -> StationBackup? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            state = .ready
            return nil
        }
        do {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            if let size = (attributes?[.size] as? NSNumber)?.intValue, size > BackupFile.maxFileSize {
                throw BackupError.tooLarge
            }
            let file: Data
            do {
                file = try Data(contentsOf: url)
            } catch {
                throw BackupError.fileError
            }
            let backup = try BackupFile.open(file, key: key)
            state = .ready
            return backup
        } catch let error as BackupError {
            state = .unreadable(error)
            throw error
        }
    }

    /// Encrypts and writes the backup. Atomic: the bytes go to a temporary file that then replaces
    /// the old one, so a crash or a full disk never leaves half a file. Throws `BackupError`.
    public func save(_ backup: StationBackup) throws {
        guard state == .ready else {
            throw BackupError.refusingToOverwrite
        }
        let file = try BackupFile.seal(backup, key: key)
        do {
            try file.write(to: url, options: .atomic)
        } catch {
            throw BackupError.fileError
        }
    }

    /// After a failed load, the supervisor chooses to start again: the unreadable file is kept next to
    /// it under another name (nothing is deleted), and saving is allowed again. Returns the new name.
    public mutating func setAsideUnreadableFile(now: Date) throws -> URL {
        guard case .unreadable = state else {
            throw BackupError.refusingToOverwrite
        }
        let stamp = Int(now.timeIntervalSince1970)
        let name = url.deletingPathExtension().lastPathComponent + "-unreadable-\(stamp)"
        let destination = url.deletingLastPathComponent().appendingPathComponent(name)
            .appendingPathExtension(url.pathExtension)
        do {
            try FileManager.default.moveItem(at: url, to: destination)
        } catch {
            throw BackupError.fileError
        }
        state = .ready
        return destination
    }
}

public enum BackupError: Error, Equatable, Sendable, CustomStringConvertible {
    case badKey
    case cannotEncrypt
    case tooLarge
    case notABackup
    case unsupportedVersion
    case cannotDecrypt
    case unreadableContents
    case fileError
    case refusingToOverwrite

    public var description: String {
        switch self {
        case .badKey:
            return "The backup key is not a 256-bit key."
        case .cannotEncrypt:
            return "The backup could not be encrypted."
        case .tooLarge:
            return "The backup file is larger than 256 MiB, so it was not read."
        case .notABackup:
            return "This file is not a QR Rounds backup, or it is cut short."
        case .unsupportedVersion:
            return "The backup was written by another version of the app."
        case .cannotDecrypt:
            return "The backup could not be decrypted: it was changed or damaged, or the Keychain's backup key "
                + "is not the one that wrote it."
        case .unreadableContents:
            return "The backup was decrypted, but its contents are invalid."
        case .fileError:
            return "The backup file could not be read or written."
        case .refusingToOverwrite:
            return "The backup file could not be read, so the station does not overwrite it. Put it aside "
                + "(or restore the right Keychain) before saving again."
        }
    }
}
