import Foundation

/// Something the supervisor must look at: shown in the app, and as a macOS notification.
public struct StationAlert: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        case refusedScan(GuardRef, reason: String)
        case missedCheckpoints(round: Int, checkpoints: [RoundCheckpoint])
        case guardDisconnectedDuringRound(GuardRef, reason: String)
        case pairingFailed(reason: String)
    }

    /// Notifications are limited per category (see `StationController.takeNotifications()`).
    public enum Category: Hashable, Sendable, CaseIterable {
        case refusedScan, missedCheckpoints, disconnection, pairing
    }

    public let id: Int
    /// The station's clock.
    public let time: Date
    public let kind: Kind

    public var category: Category {
        switch kind {
        case .refusedScan:
            return .refusedScan
        case .missedCheckpoints:
            return .missedCheckpoints
        case .guardDisconnectedDuringRound:
            return .disconnection
        case .pairingFailed:
            return .pairing
        }
    }

    /// The notification's title. Generic on purpose, like `notificationBody`: notifications can show
    /// on the lock screen and stay in Notification Center, so they carry no names, positions or
    /// codes (data minimization). The details are in the app.
    public var title: String {
        switch category {
        case .refusedScan:
            return "Scan refused"
        case .missedCheckpoints:
            return "Round not completed in time"
        case .disconnection:
            return "Phone disconnected during a round"
        case .pairing:
            return "Pairing attempt failed"
        }
    }

    public var notificationBody: String {
        "Open QR Rounds Station for the details."
    }

    /// The full text, shown in the app only.
    public var message: String {
        switch kind {
        case let .refusedScan(guardRef, reason):
            return "\(guardRef.name): scan refused. \(reason)"
        case let .missedCheckpoints(round, checkpoints):
            return "Round \(round) reached its time limit. Not visited: "
                + checkpoints.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ") + "."
        case let .guardDisconnectedDuringRound(guardRef, reason):
            return "\(guardRef.name)'s phone disconnected during the round. \(reason)"
        case let .pairingFailed(reason):
            return "A pairing attempt failed. \(reason)"
        }
    }

    /// The guard this alert is about, if any.
    public var guardID: Data? {
        switch kind {
        case let .refusedScan(guardRef, _), let .guardDisconnectedDuringRound(guardRef, _):
            return guardRef.id
        case .missedCheckpoints, .pairingFailed:
            return nil
        }
    }
}
