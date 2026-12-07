import Foundation
import CryptoKit
import LocalAuthentication
import Security
import QRRoundsCore

/// The guard's signing key: it signs every handshake and every scan.
///
/// On an iPhone it is a P-256 key made inside the Secure Enclave (CryptoKit
/// `SecureEnclave.P256.Signing.PrivateKey`). The private key never leaves the chip: the Keychain only
/// keeps the key's `dataRepresentation`, a blob that only this iPhone's Secure Enclave can use. The
/// key's access control is "private key usage" + "biometry current set", "when unlocked, this device
/// only":
/// - every signature needs Face ID, checked by the Secure Enclave itself, so the app can't skip it;
/// - if the enrolled faces change, the key stops working for good, and the phone must pair again;
/// - the key is never in a backup that could be restored onto another iPhone.
///
/// In the Simulator, in Debug builds only, there is no Secure Enclave: a software key is used instead,
/// and the app shows "Simulator: not secure". A Release build in the Simulator, or an iPhone without a
/// Secure Enclave, refuses to run (fail secure).
enum GuardKeys {
    private static let account = "guard-key"

    /// True when the key is the Simulator's software key (the app shows a banner).
    static var isSimulatorKey: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// The saved key, or nil if there is none yet. Throws `GuardKeysError` or `KeychainError`.
    static func load() throws -> (any ScanSigner)? {
        try checkDevice()
        guard let saved = try Keychain.read(account: account) else {
            return nil
        }
        #if DEBUG && targetEnvironment(simulator)
        guard let key = try? P256.Signing.PrivateKey(rawRepresentation: saved) else {
            throw GuardKeysError.unusableKey
        }
        return SimulatorSigner(key: key)
        #else
        do {
            return try SecureEnclaveSigner(dataRepresentation: saved)
        } catch {
            throw GuardKeysError.unusableKey
        }
        #endif
    }

    /// Makes and saves a new key (before pairing). Face ID must be set up on the iPhone.
    static func create() throws -> any ScanSigner {
        try checkDevice()
        #if DEBUG && targetEnvironment(simulator)
        let key = P256.Signing.PrivateKey()
        try Keychain.save(key.rawRepresentation, account: account)
        return SimulatorSigner(key: key)
        #else
        try checkFaceID()
        var error: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                           [.privateKeyUsage, .biometryCurrentSet], &error) else {
            throw GuardKeysError.keyNotCreated
        }
        let key: SecureEnclave.P256.Signing.PrivateKey
        do {
            key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        } catch {
            throw GuardKeysError.keyNotCreated
        }
        try Keychain.save(key.dataRepresentation, account: account)
        return try SecureEnclaveSigner(dataRepresentation: key.dataRepresentation)
        #endif
    }

    /// Unpairing: the key is gone for good (the station should revoke it too).
    static func delete() throws {
        try Keychain.delete(account: account)
    }

    /// Release builds don't run in the Simulator, and an iPhone without a Secure Enclave can't keep the
    /// guard's key safe: both refuse to run.
    private static func checkDevice() throws {
        #if targetEnvironment(simulator)
        #if !DEBUG
        throw GuardKeysError.simulatorRelease
        #endif
        #else
        guard SecureEnclave.isAvailable else {
            throw GuardKeysError.noSecureEnclave
        }
        #endif
    }

    /// A key with "biometry current set" needs enrolled faces. Asking first gives the guard a clear
    /// reason (this call shows nothing on screen).
    private static func checkFaceID() throws {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            switch (error as? LAError)?.code {
            case .biometryNotEnrolled?:
                throw GuardKeysError.faceIDNotEnrolled
            case .passcodeNotSet?:
                throw GuardKeysError.passcodeNotSet
            case .biometryLockout?:
                throw GuardKeysError.faceIDLocked
            default:
                throw GuardKeysError.faceIDUnavailable
            }
        }
    }
}

enum GuardKeysError: Error, CustomStringConvertible {
    case noSecureEnclave
    case simulatorRelease
    case faceIDNotEnrolled
    case passcodeNotSet
    case faceIDLocked
    case faceIDUnavailable
    case keyNotCreated
    case unusableKey

    var description: String {
        switch self {
        case .noSecureEnclave:
            return "This iPhone has no Secure Enclave, so QR Rounds can't keep the guard's key safe on it. "
                + "It won't run here."
        case .simulatorRelease:
            return "Release builds don't run in the Simulator: they need the Secure Enclave of a real iPhone."
        case .faceIDNotEnrolled:
            return "Set up Face ID first (Settings › Face ID & Passcode), then open QR Rounds again."
        case .passcodeNotSet:
            return "Set a passcode and Face ID first (Settings › Face ID & Passcode), then open QR Rounds again."
        case .faceIDLocked:
            return "Face ID is locked after too many tries. Unlock the iPhone with its passcode, then try again."
        case .faceIDUnavailable:
            return "Face ID is off for QR Rounds, or not available. Turn it on in Settings › QR Rounds › Face ID, "
                + "then try again."
        case .keyNotCreated:
            return "The Secure Enclave could not make the guard's key. Restart the iPhone and try again."
        case .unusableKey:
            return "This iPhone's key can't be used any more (for example, the phone was restored from a "
                + "backup). Unpair this iPhone, then pair it again with the supervisor."
        }
    }
}

/// Signs with the Secure Enclave key. Every signature gets a new LocalAuthentication context, so Face
/// ID is asked every time: an earlier success is never reused. The call waits for the guard: the app
/// makes it off the main thread (`GuardEngine`).
struct SecureEnclaveSigner: ScanSigner {
    private let dataRepresentation: Data
    let publicKey: P256.Signing.PublicKey

    init(dataRepresentation: Data) throws {
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: dataRepresentation)
        self.dataRepresentation = dataRepresentation
        publicKey = key.publicKey
    }

    func signature(for data: Data) throws -> Data {
        let context = LAContext()
        context.localizedReason = "Sign with your QR Rounds key"
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: dataRepresentation,
                                                             authenticationContext: context)
        return try key.signature(for: data).rawRepresentation
    }
}

#if DEBUG && targetEnvironment(simulator)
/// SIMULATOR, DEBUG BUILDS ONLY: a software key, kept in the Simulator's Keychain. Anyone with the
/// Mac's files could copy it. Never compiled into a Release build or a build for a real iPhone.
struct SimulatorSigner: ScanSigner {
    let key: P256.Signing.PrivateKey

    var publicKey: P256.Signing.PublicKey {
        key.publicKey
    }

    func signature(for data: Data) throws -> Data {
        try key.signature(for: data).rawRepresentation
    }
}
#endif
