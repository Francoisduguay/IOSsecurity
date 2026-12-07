import Foundation
import CryptoKit

/// The one source of randomness in QRRoundsCore: CryptoKit's secure random number generator.
///
/// Serials, nonces and challenges must be unpredictable. A non-cryptographic generator can be
/// predicted from a few of its outputs (slide 9: "non-cryptographic randomness").
enum SecureRandom {
    /// `count` random bytes. Only called with small fixed sizes (8 or 16 bytes): CryptoKit stops
    /// the program if the size is not a positive whole number of bytes.
    static func bytes(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }
}
