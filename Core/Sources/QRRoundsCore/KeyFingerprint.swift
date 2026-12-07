import Foundation
import CryptoKit

/// A public key's fingerprint, to compare keys by eye: SHA-256 of the key's X9.63 bytes, the first
/// 16 bytes in hexadecimal, in groups of 4 ("1A2B 3C4D …"). Same idea as SSH's SHA256 fingerprints.
///
/// The station shows its own; the phone (phase 4) shows the station key it pinned at pairing, so the
/// supervisor can check that both screens show the same. 16 bytes (128 bits): making another key
/// with the same fingerprint would take about 2^128 tries.
public enum KeyFingerprint {
    /// Bytes of the hash that are shown.
    static let shownBytes = 16

    /// "1A2B 3C4D 5E6F 7A8B 9C0D 1E2F 3A4B 5C6D"
    public static func text(for key: P256.Signing.PublicKey) -> String {
        let hex = Array(digest(of: key).hexEncodedString().uppercased())
        return stride(from: 0, to: hex.count, by: 4)
            .map { String(hex[$0..<min($0 + 4, hex.count)]) }
            .joined(separator: " ")
    }

    /// The first 4 hex digits ("1A2B"), only to tell stations apart by name (the Bonjour name
    /// "QR Rounds 1A2B"). It proves nothing: the handshake checks the whole key.
    public static func short(for key: P256.Signing.PublicKey) -> String {
        digest(of: key).prefix(2).hexEncodedString().uppercased()
    }

    private static func digest(of key: P256.Signing.PublicKey) -> Data {
        Data(SHA256.hash(data: key.x963Representation).prefix(shownBytes))
    }
}
