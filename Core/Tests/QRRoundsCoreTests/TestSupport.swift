import Foundation
import CryptoKit
import QRRoundsCore

/// A clock the tests move by hand.
final class TestClock {
    var now: Date

    init(_ now: Date) {
        self.now = now
    }

    func advance(by seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
    }

    /// `now` in milliseconds since 1970, as a scan report writes it.
    var millis: Int64 {
        Int64((now.timeIntervalSince1970 * 1000).rounded())
    }
}

/// The station side for tests: its key, its registry and its scan verifier, on a test clock.
/// A class, so helpers can ask it for challenges without passing it `inout`.
final class TestStation {
    let key = P256.Signing.PrivateKey()
    let clock: TestClock
    var registry = CheckpointRegistry()
    private var verifier: ScanVerifier

    init(clock: TestClock) {
        self.clock = clock
        verifier = ScanVerifier(stationKey: key.publicKey, now: { clock.now })
    }

    func challenge(for phone: SoftwareSigner) -> Data {
        verifier.issueChallenge(for: phone.publicKey)
    }

    /// Checks `scan` as if it came from `phone` (the key registered at pairing).
    func verify(_ scan: SignedScan, from phone: SoftwareSigner) -> ScanVerdict {
        verifier.verify(scan, guardKey: phone.publicKey, registry: registry)
    }

    /// The current code of a checkpoint in the registry.
    func code(for checkpoint: Checkpoint) throws -> String {
        try registry.code(for: checkpoint.id, signingKey: key)
    }
}

extension SoftwareSigner {
    /// A hacked phone: builds any report it wants and signs it correctly, skipping its own checks.
    func hackedSign(_ report: ScanReport) throws -> SignedScan {
        let bytes = try JSONEncoder().encode(report)
        return SignedScan(report: bytes, signature: try signature(for: Data("QRR1-SCAN\u{0}".utf8) + bytes))
    }
}

/// A made-up site for the zone tests.
enum TestSite {
    static let latitude = 45.0
    static let longitude = 5.0

    /// A GPS fix `meters` due north of the site. Along a meridian the haversine distance is exactly
    /// R × Δlatitude, so the fix is `meters` away (to a nanometer, see `GeoDistanceTests`).
    static func fix(metersNorth meters: Double, accuracy: Double) -> GeoFix {
        GeoFix(latitude: latitude + meters / GeoDistance.earthRadiusMeters * 180 / .pi, longitude: longitude,
               accuracyMeters: accuracy)
    }

    static func zone(radius: Double) throws -> CheckpointZone {
        try CheckpointZone(latitude: latitude, longitude: longitude, radiusMeters: radius)
    }
}

func rejection(_ verdict: ScanVerdict) -> ScanRejection? {
    if case .rejected(let reason) = verdict { return reason }
    return nil
}

func accepted(_ verdict: ScanVerdict) -> AcceptedScan? {
    if case .accepted(let scan) = verdict { return scan }
    return nil
}
