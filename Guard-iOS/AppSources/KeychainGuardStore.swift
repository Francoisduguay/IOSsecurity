import Foundation
import Security
import QRRoundsCore

/// What the phone keeps between launches, all in the Keychain, "when unlocked, this device only"
/// (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`): never synced to iCloud, never restored onto
/// another iPhone. The app writes no files of its own.
///
/// - `pairing`: the station's public key, its Bonjour name and the guard's name (JSON, read back with
///   Core's checks, `GuardPairing`);
/// - `counter`: the last scan number used, 8 bytes (`GuardCounter`). Saved before each scan leaves;
/// - `location-consent`: the guard accepted the consent screen (docs/privacy-gdpr.md, section 7);
/// - `guard-key`: the guard's key (see `GuardKeys`).
final class KeychainGuardStore: GuardStore {
    private static let pairingAccount = "pairing"
    private static let counterAccount = "counter"
    private static let consentAccount = "location-consent"
    /// Changes if the consent text changes, so the guard sees the new one.
    private static let consentVersion = Data("consent-v1".utf8)

    /// The saved pairing and counter, as read at launch.
    struct Saved {
        let pairing: GuardPairing?
        let counter: UInt64
    }

    // MARK: GuardStore (called on the engine's queue; the Keychain is thread-safe)

    func savePairing(_ pairing: GuardPairing) throws {
        try Keychain.save(JSONEncoder().encode(pairing), account: Self.pairingAccount)
    }

    func saveCounter(_ counter: UInt64) throws {
        try Keychain.save(GuardCounter.encode(counter), account: Self.counterAccount)
    }

    // MARK: Launch

    /// Reads the pairing and the counter, with Core's checks. Anything inconsistent is refused, never
    /// repaired: a counter that went back would make the station refuse every scan as a replay.
    func load() throws -> Saved {
        let pairingData = try Keychain.read(account: Self.pairingAccount)
        let counterData = try Keychain.read(account: Self.counterAccount)
        guard let pairingData else {
            // Not paired. A counter left from an earlier pairing is ignored: pairing saves 0 first.
            return Saved(pairing: nil, counter: 0)
        }
        guard let pairing = try? JSONDecoder().decode(GuardPairing.self, from: pairingData) else {
            throw SavedStateError.damagedPairing
        }
        guard let counterData, let counter = GuardCounter.decode(counterData) else {
            throw SavedStateError.missingCounter
        }
        return Saved(pairing: pairing, counter: counter)
    }

    /// Unpairing: forgets the pairing, the counter and the consent (the next guard sees the consent
    /// screen again). The key is deleted by `GuardKeys.delete()`.
    func deleteAll() throws {
        try Keychain.delete(account: Self.pairingAccount)
        try Keychain.delete(account: Self.counterAccount)
        try Keychain.delete(account: Self.consentAccount)
    }

    // MARK: Consent

    func consentGiven() -> Bool {
        (try? Keychain.read(account: Self.consentAccount)) == Self.consentVersion
    }

    func saveConsent() throws {
        try Keychain.save(Self.consentVersion, account: Self.consentAccount)
    }

    func withdrawConsent() throws {
        try Keychain.delete(account: Self.consentAccount)
    }
}

enum SavedStateError: Error, CustomStringConvertible {
    case damagedPairing
    case missingCounter

    var description: String {
        switch self {
        case .damagedPairing:
            return "The saved pairing is damaged. Unpair this iPhone, then pair it again with the supervisor."
        case .missingCounter:
            return "The saved scan counter is missing, so the station would refuse this phone's scans. Unpair "
                + "this iPhone, then pair it again with the supervisor."
        }
    }
}

enum KeychainError: Error, CustomStringConvertible {
    case status(OSStatus)
    case unexpectedData

    var description: String {
        switch self {
        case .status(let status):
            return "Keychain error \(status)."
        case .unexpectedData:
            return "The Keychain returned unexpected data."
        }
    }
}

/// Generic password items of this app.
enum Keychain {
    private static let service = "QRRoundsGuard"

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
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

    /// Replaces the item's data, or adds the item: readable only while the iPhone is unlocked, on this
    /// iPhone only, never synced. Durable when it returns.
    static func save(_ data: Data, account: String) throws {
        let query = baseQuery(account: account)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        switch status {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else {
                throw KeychainError.status(added)
            }
        default:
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
