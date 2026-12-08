import Foundation
import CryptoKit
import Security

/// The station's two keys, kept in the Keychain:
/// - the station's signing key (P-256): signs checkpoint codes, handshakes and station messages;
/// - the backup key (AES-256): encrypts the backup file.
///
/// Both are generic password items in the data protection keychain, accessible only when the Mac is
/// unlocked, and only on this Mac (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`): they are never
/// synced to iCloud nor restored onto another Mac. On macOS the data protection keychain needs a
/// keychain access group entitlement backed by a provisioning profile (TN3137): the setup guide adds
/// the Keychain Sharing capability. Without it, every call fails with errSecMissingEntitlement
/// (-34018), and the station refuses to start (fail secure) instead of falling back silently.
struct StationKeys {
    let signingKey: P256.Signing.PrivateKey
    let backupKey: SymmetricKey

    private static let signingAccount = "station-signing-key"
    private static let backupAccount = "backup-key"

    /// The keys, or new ones on the very first launch (no keys and no backup file yet).
    /// Throws `StationKeysError` or `KeychainError`.
    ///
    /// The first launch saves a backup at once, so keys without a backup file mean the file was
    /// deleted or moved: that is refused (`missingBackup`) unless the supervisor chose to start a new
    /// station (`allowMissingBackup`). Otherwise deleting the file would quietly empty the log.
    static func loadOrCreate(backupFileExists: Bool, allowMissingBackup: Bool = false) throws -> StationKeys {
        let signing = try KeychainStore.read(account: signingAccount)
        let backup = try KeychainStore.read(account: backupAccount)
        switch (signing, backup) {
        case let (signing?, backup?):
            guard backup.count == 32, let signingKey = try? P256.Signing.PrivateKey(rawRepresentation: signing) else {
                throw StationKeysError.damagedKeys
            }
            guard backupFileExists || allowMissingBackup else {
                throw StationKeysError.missingBackup
            }
            return StationKeys(signingKey: signingKey, backupKey: SymmetricKey(data: backup))
        case (nil, nil) where !backupFileExists:
            // First launch. CryptoKit makes both keys from the system's secure random generator.
            let keys = StationKeys(signingKey: P256.Signing.PrivateKey(), backupKey: SymmetricKey(size: .bits256))
            try KeychainStore.add(keys.signingKey.rawRepresentation, account: signingAccount)
            try KeychainStore.add(keys.backupKey.withUnsafeBytes { Data($0) }, account: backupAccount)
            return keys
        default:
            // Keys missing while a backup exists, or only one key: never make new keys silently
            // (the phones would no longer recognize the station, and the backup would be unreadable).
            throw StationKeysError.missingKeys
        }
    }

    /// Forgets both keys: only for "Start a new station", after the old backup was put aside.
    static func deleteAll() throws {
        try KeychainStore.delete(account: signingAccount)
        try KeychainStore.delete(account: backupAccount)
    }
}

enum StationKeysError: Error, CustomStringConvertible {
    case missingKeys
    case damagedKeys
    case missingBackup

    var description: String {
        switch self {
        case .missingKeys:
            return "The station's keys are missing from the Keychain, but a backup file exists (or only one key "
                + "is left). The station does not make new keys on its own: the phones would no longer recognize "
                + "it and the backup could not be read."
        case .damagedKeys:
            return "The station's keys in the Keychain are damaged."
        case .missingBackup:
            return "The station's backup file is missing, but its keys are in the Keychain: the file was deleted "
                + "or moved, with the log in it. Put station.qrrbackup back (see Station-macOS/SETUP.md, "
                + "Troubleshooting) and open the app again, or start a new, empty station: its keys stay, the "
                + "phones must pair again."
        }
    }
}

enum KeychainError: Error, CustomStringConvertible {
    case status(OSStatus)
    case unexpectedData

    var description: String {
        switch self {
        case .status(-34018):
            return "Keychain error -34018 (missing entitlement): add the Keychain Sharing capability to the "
                + "QRRoundsStation target, as in Station-macOS/SETUP.md, then build again."
        case .status(let status):
            return "Keychain error \(status)."
        case .unexpectedData:
            return "The Keychain returned unexpected data."
        }
    }
}

/// Generic password items of this app in the data protection keychain.
enum KeychainStore {
    private static let service = "QRRoundsStation"

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }

    /// The item's data, or nil if there is none.
    static func read(account: String) throws -> Data? {
        var query = baseQuery(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else {
                throw KeychainError.unexpectedData
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError.status(status)
        }
    }

    /// Adds a new item, readable only while the Mac is unlocked, on this Mac only, never synced.
    static func add(_ data: Data, account: String) throws {
        var query = baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecAttrSynchronizable as String] = false
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeychainError.status(status)
        }
    }

    static func delete(account: String) throws {
        let status = SecItemDelete(baseQuery(account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }
}
