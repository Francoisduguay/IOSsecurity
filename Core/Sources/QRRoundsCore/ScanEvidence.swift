import Foundation
import CryptoKit

/// Checks again a scan kept in the round log, at any time after it was received (non-repudiation,
/// STRIDE "R"). The log keeps the exact bytes the phone signed, so anyone with the guard's public key
/// and the station's public key can check them: the supervisor, an auditor, a court.
///
/// Checked again: the guard's signature over the exact bytes (with the `QRR1-SCAN` label), that the
/// report is readable, and that the checkpoint code inside it is signed by the station.
/// Not checked again: the time window, replay, challenge, registry and zone. They depend on the
/// moment the scan was received, and the station checked them then (see `ScanVerifier`).
public enum ScanEvidence {
    /// What the evidence proves: this report, about this checkpoint, signed by the guard's phone.
    public struct Checked: Equatable, Sendable {
        public let report: ScanReport
        /// The checkpoint as written in the station-signed code inside the report.
        public let checkpoint: Checkpoint
    }

    /// Throws `EvidenceError`.
    public static func check(_ scan: SignedScan, guardKey: P256.Signing.PublicKey,
                             stationKey: P256.Signing.PublicKey) throws -> Checked {
        // The same order as the station's verifier: size, then the signature, then the contents.
        guard scan.report.count <= SignedScan.maxReportSize,
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: scan.signature),
              guardKey.isValidSignature(signature, for: SignedScan.domain + scan.report) else {
            throw EvidenceError.badGuardSignature
        }
        guard let report = try? JSONDecoder().decode(ScanReport.self, from: scan.report) else {
            throw EvidenceError.unreadableReport
        }
        guard let checkpoint = try? CheckpointCode.verify(report.checkpointCode, stationKey: stationKey) else {
            throw EvidenceError.badCheckpointCode
        }
        return Checked(report: report, checkpoint: checkpoint)
    }
}

extension ScanRecord {
    /// Checks this log line against its evidence: the guard's signature (with the key named in the
    /// line), the station's signature on the checkpoint code, and the same checkpoint as the line.
    /// Throws `EvidenceError`.
    public func checkEvidence(stationKey: P256.Signing.PublicKey) throws -> ScanEvidence.Checked {
        guard let guardKey = try? P256.Signing.PublicKey(x963Representation: guardRef.id) else {
            throw EvidenceError.badGuardSignature
        }
        let checked = try ScanEvidence.check(evidence, guardKey: guardKey, stationKey: stationKey)
        guard checked.checkpoint.id == checkpointID else {
            throw EvidenceError.doesNotMatchLog
        }
        return checked
    }
}

public enum EvidenceError: Error, Equatable, Sendable, CustomStringConvertible {
    case badGuardSignature
    case unreadableReport
    case badCheckpointCode
    case doesNotMatchLog
    case noEvidence

    public var description: String {
        switch self {
        case .badGuardSignature:
            return "The guard's signature does not match these bytes: the evidence was changed, or is from another phone."
        case .unreadableReport:
            return "The signed report can't be read."
        case .badCheckpointCode:
            return "The checkpoint code inside the report is not signed by this station."
        case .doesNotMatchLog:
            return "The evidence is about another checkpoint than the log line."
        case .noEvidence:
            return "This log entry is not an accepted scan, so it has no evidence."
        }
    }
}
