import Foundation
import CryptoKit

/// Station side: decides whether a signed scan goes into the round log.
///
/// `verify` runs six checks, in this order:
/// 1. the size of the report (cheap), then the guard's signature over the exact bytes received;
/// 2. decode, version, field sizes, a GPS position that can exist;
/// 3. replay checks (timestamp, nonce, counter) and the one-time challenge, whose state is saved
///    before going on;
/// 4. the checkpoint code is signed by this station;
/// 5. the checkpoint is in this station's registry, with its current serial;
/// 6. the zone: the phone was close enough to the checkpoint.
///
/// Nothing is trusted before the signature (1), and nothing is remembered before the report is known
/// to be well formed (2). From check 3 on, a scan uses up what it presented even if it is refused.
public struct ScanVerifier {
    /// GPS accuracy (m) beyond which a reading adds no more than this to the zone's radius.
    public static let accuracyCapMeters = 50.0
    /// GPS accuracy (m) beyond which an accepted scan gets a warning.
    public static let lowAccuracyMeters = 100.0
    /// Slack for floating-point rounding in the zone check (1 mm): a position exactly on the edge of
    /// the zone can compute as a fraction of a nanometer outside it.
    static let zoneToleranceMeters = 0.001

    public let stationKey: P256.Signing.PublicKey
    public let maxClockSkew: TimeInterval
    /// The station's clock. Injected so tests can use a fixed time.
    private let now: () -> Date
    /// One replay memory per phone, keyed by the phone's public key.
    private var replayGuards: [Data: ReplayGuard] = [:]
    /// The one-time challenges sent to phones.
    private var challenges = ScanChallenges()

    public init(stationKey: P256.Signing.PublicKey, maxClockSkew: TimeInterval = 120,
                now: @escaping () -> Date = Date.init) {
        self.stationKey = stationKey
        self.maxClockSkew = maxClockSkew
        self.now = now
    }

    /// The highest scan counter accepted from each phone (by public key, X9.63), for the station's backup.
    public var lastCounters: [Data: UInt64] {
        replayGuards.compactMapValues { $0.lastCounter > 0 ? $0.lastCounter : nil }
    }

    /// Restores the counters saved in the station's backup. After a restart, a phone's next scan is
    /// still compared with its last accepted one: an old scan is still refused by its number, and the
    /// next scan doesn't look like a gap ("scans never arrived").
    public mutating func restore(lastCounters: [Data: UInt64]) {
        for (phone, counter) in lastCounters {
            replayGuards[phone] = ReplayGuard(maxClockSkew: maxClockSkew, lastCounter: counter)
        }
    }

    /// A new one-time challenge for the phone whose public key is `guardKey`, to send to that phone.
    /// Its next scan must contain it. The phone's previous challenge stops working.
    /// Call it only for paired phones: the station keeps a little memory for each phone it issues to.
    public mutating func issueChallenge(for guardKey: P256.Signing.PublicKey) -> Data {
        challenges.issue(to: guardKey.x963Representation, now: now())
    }

    /// Checks a scan received from the phone whose public key is `guardKey` (known from pairing),
    /// against the station's current `registry` of checkpoints.
    public mutating func verify(_ scan: SignedScan, guardKey: P256.Signing.PublicKey,
                                registry: CheckpointRegistry) -> ScanVerdict {
        // 1. The size first: it costs nothing, and a huge report is refused before it is even hashed.
        //    Then the guard's signature, over the exact bytes received. Nothing in the report is trusted
        //    (or even parsed) before this. The JSON is never re-encoded to verify: the signature is
        //    only valid for the exact bytes the phone signed.
        guard scan.report.count <= SignedScan.maxReportSize else {
            return .rejected(.malformedReport)
        }
        guard let signature = try? P256.Signing.ECDSASignature(rawRepresentation: scan.signature),
              guardKey.isValidSignature(signature, for: SignedScan.domain + scan.report) else {
            return .rejected(.badSignature)
        }

        // 2. Decode, then check the version, the size of the random fields and that the position can
        //    exist. The bytes are authentic, but a buggy or hacked phone can still sign nonsense.
        //    A missing challenge gets its own reason, at check 3.
        guard let report = try? JSONDecoder().decode(ScanReport.self, from: scan.report),
              report.version == ScanReport.currentVersion,
              report.nonce.count == ScanReport.nonceSize,
              report.challenge.map({ $0.count == ScanChallenges.size }) ?? true,
              report.location?.isPlausible ?? true else {
            return .rejected(.malformedReport)
        }

        // 3. Replay checks and the challenge, with this phone's own memory. Both run, and both keep
        //    what they saw, BEFORE checks 4 to 6 and whatever their result: a correctly signed scan
        //    uses up its nonce, its counter number and its challenge, so neither these bytes nor this
        //    challenge ever get a second try. If both fail, the replay reason is the one reported.
        let phoneID = guardKey.x963Representation
        let currentTime = now()
        var refusal: ScanRejection?
        var replayGuard = replayGuards[phoneID] ?? ReplayGuard(maxClockSkew: maxClockSkew)
        var skipped: UInt64 = 0
        do {
            skipped = try replayGuard.check(nonce: report.nonce, counter: report.counter,
                                            scannedAt: report.scannedAt, now: currentTime)
        } catch let error as ReplayError {
            refusal = ScanRejection(error)
        } catch {
            refusal = .malformedReport // Not reachable: check(...) only throws ReplayError.
        }
        replayGuards[phoneID] = replayGuard
        do {
            try challenges.redeem(report.challenge, from: phoneID, now: currentTime)
        } catch let error as ChallengeError {
            refusal = refusal ?? ScanRejection(error)
        } catch {
            refusal = refusal ?? .malformedReport // Not reachable: redeem(...) only throws ChallengeError.
        }
        if let refusal {
            return .rejected(refusal)
        }

        // 4. The checkpoint code inside the report must be signed by THIS station. The phone checked
        //    it too, but a hacked phone can skip its own check: the station never trusts it.
        guard let checkpoint = try? CheckpointCode.verify(report.checkpointCode, stationKey: stationKey) else {
            return .rejected(.forgedCheckpoint)
        }

        // 5. The checkpoint must still be in this station's registry, with its current serial. A
        //    deleted checkpoint, or an old printed or photographed code after a regeneration, still
        //    carries a valid station signature: only the registry can refuse it.
        guard let current = registry.checkpoint(id: checkpoint.id) else {
            return .rejected(.deletedCheckpoint)
        }
        guard current.serial == checkpoint.serial else {
            return .rejected(.outdatedCheckpointCode)
        }

        var warnings: [ScanWarning] = []
        if skipped > 0 { warnings.append(.skippedCounters(skipped)) }

        // 6. The zone, from the station's own record of the checkpoint.
        if let zone = current.zone {
            // Without a GPS position, the scan can't show where it was made: refused (fail secure).
            guard let location = report.location else {
                return .rejected(.noLocationInZone)
            }
            // A vague GPS fix widens the zone, but by 50 m at most: claiming a bad fix doesn't let a
            // phone be accepted from far away.
            let allowed = zone.radiusMeters + min(location.accuracyMeters, Self.accuracyCapMeters)
            guard let distance = zone.distanceMeters(to: location) else {
                return .rejected(.malformedReport) // Not reachable: the position and the zone were checked.
            }
            guard distance <= allowed + Self.zoneToleranceMeters else {
                return .rejected(.outsideZone(distanceMeters: Int(distance.rounded()),
                                              allowedMeters: Int(allowed.rounded())))
            }
            if location.accuracyMeters > Self.lowAccuracyMeters {
                warnings.append(.lowAccuracy)
            }
        } else if report.location == nil {
            warnings.append(.noLocation)
        }
        return .accepted(AcceptedScan(checkpoint: current, report: report, signedScan: scan, warnings: warnings))
    }
}

public enum ScanVerdict: Equatable, Sendable {
    case accepted(AcceptedScan)
    case rejected(ScanRejection)
}

/// A scan that passed every check, ready for the round log.
public struct AcceptedScan: Equatable, Sendable {
    /// The checkpoint, as the station's registry has it.
    public let checkpoint: Checkpoint
    public let report: ScanReport
    /// The exact bytes and signature received: the evidence kept in the round log, which anyone with
    /// the guard's and the station's public keys can check again later (see `ScanEvidence`).
    public let signedScan: SignedScan
    /// Accepted, but the supervisor should look at it.
    public let warnings: [ScanWarning]
}

public enum ScanWarning: Equatable, Sendable, CustomStringConvertible {
    /// Counter numbers were skipped: that many scans from this phone never arrived.
    case skippedCounters(UInt64)
    /// The phone had no GPS fix for this scan (checkpoint without a zone).
    case noLocation
    /// The GPS fix was worse than 100 m: the zone check counted at most 50 m of it.
    case lowAccuracy

    public var description: String {
        switch self {
        case .skippedCounters(let count):
            return "\(count) earlier scan(s) from this phone never arrived."
        case .noLocation:
            return "The phone had no GPS position for this scan."
        case .lowAccuracy:
            return "The GPS position was imprecise (accuracy worse than 100 m)."
        }
    }
}

public enum ScanRejection: Error, Equatable, Sendable, CustomStringConvertible {
    case badSignature
    case malformedReport
    case staleTimestamp
    case replayedNonce
    case counterRollback
    case missingChallenge
    case unknownChallenge
    case expiredChallenge
    case usedChallenge
    case replacedChallenge
    case challengeForAnotherPhone
    case forgedCheckpoint
    case deletedCheckpoint
    case outdatedCheckpointCode
    case noLocationInZone
    case outsideZone(distanceMeters: Int, allowedMeters: Int)

    init(_ error: ReplayError) {
        switch error {
        case .staleTimestamp: self = .staleTimestamp
        case .replayedNonce: self = .replayedNonce
        case .counterRollback: self = .counterRollback
        }
    }

    init(_ error: ChallengeError) {
        switch error {
        case .missing: self = .missingChallenge
        case .unknown: self = .unknownChallenge
        case .expired: self = .expiredChallenge
        case .alreadyUsed: self = .usedChallenge
        case .replaced: self = .replacedChallenge
        case .issuedToAnotherPhone: self = .challengeForAnotherPhone
        }
    }

    /// One sentence for the round log.
    public var description: String {
        switch self {
        case .badSignature:
            return "Refused: the scan was not signed by this guard's phone, or was changed after signing."
        case .malformedReport:
            return "Refused: the scan report is too large or unreadable, has an unknown version, a field of the "
                + "wrong size, or an impossible GPS position."
        case .staleTimestamp:
            return "Refused: the scan's time is too far from the station's clock (old or replayed scan)."
        case .replayedNonce:
            return "Refused: this exact scan was already received (replay)."
        case .counterRollback:
            return "Refused: the scan number did not go up, so this is an old scan sent again."
        case .missingChallenge:
            return "Refused: the scan does not answer a challenge from the station."
        case .unknownChallenge:
            return "Refused: the scan's challenge was not issued by this station (or the station restarted since)."
        case .expiredChallenge:
            return "Refused: the scan's challenge had expired (more than 5 minutes old)."
        case .usedChallenge:
            return "Refused: the scan's challenge was already used (a challenge works only once)."
        case .replacedChallenge:
            return "Refused: the scan's challenge had been replaced by a newer one."
        case .challengeForAnotherPhone:
            return "Refused: the scan's challenge was issued to another phone."
        case .forgedCheckpoint:
            return "Refused: the checkpoint QR code in the scan is not a valid code signed by this station."
        case .deletedCheckpoint:
            return "Refused: this checkpoint was deleted from the station."
        case .outdatedCheckpointCode:
            return "Refused: this QR code was replaced by a newer one (an old printed or photographed code)."
        case .noLocationInZone:
            return "Refused: this checkpoint has a zone, and the scan has no GPS position."
        case let .outsideZone(distance, allowed):
            return "Refused: the phone was \(distance) m from the checkpoint, and its zone allows \(allowed) m."
        }
    }
}
