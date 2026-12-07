import Foundation

/// Station side: one-time challenges for scans (challenge-response, slide 18).
///
/// The station gives each connected phone a fresh random challenge. The guard's scan report must
/// contain it, and the guard's signature covers it (see `ScanReport.challenge`). Threats addressed:
/// - replay: a recorded scan is refused, because its challenge is already used up;
/// - a scan prepared in advance, or made away from the station: the phone needs a challenge it
///   received from the station in the last 5 minutes;
/// - several scans at once from one phone: one outstanding challenge per phone, used once.
///
/// The challenge is not a secret: knowing it is useless without the guard's private key. So a
/// plain dictionary lookup is fine here (no constant-time comparison needed).
public struct ScanChallenges: Sendable {
    /// Size of a challenge, in bytes.
    public static let size = 16
    /// How long a challenge stays valid, in seconds: 5 minutes at most.
    public static let lifetime: TimeInterval = 300
    /// How many old challenges are kept per phone, only to explain a refusal ("already used",
    /// "replaced"). Older ones are forgotten, then refused as unknown: memory stays bounded.
    public static let retiredMemory = 8

    /// Each phone's challenges, keyed by the phone's public key.
    private var phones: [Data: PhoneChallenges] = [:]

    public init() {}

    /// How many challenges are remembered right now, current and old (it stays small).
    public var rememberedCount: Int {
        phones.values.reduce(0) { $0 + ($1.current == nil ? 0 : 1) + $1.retired.count }
    }

    /// A new challenge for this phone, to send to it. The phone's previous challenge stops working.
    public mutating func issue(to phone: Data, now: Date) -> Data {
        retireCurrent(of: phone, because: .replaced)
        let value = SecureRandom.bytes(Self.size)
        phones[phone, default: PhoneChallenges()].current = Issued(value: value, issuedAt: now)
        return value
    }

    /// Uses up the challenge presented in a scan from `phone`, or throws `ChallengeError`.
    ///
    /// Call it only once the scan's signature is known to be the guard's: someone without the
    /// guard's key must not be able to use up the guard's challenge.
    /// A matching challenge is used up right away, even if it has expired, and even if a later
    /// check refuses the scan: it never gets a second try.
    public mutating func redeem(_ challenge: Data?, from phone: Data, now: Date) throws {
        guard let challenge else {
            throw ChallengeError.missing
        }
        // 1. This phone's current challenge: valid once, for `lifetime` seconds.
        if let current = phones[phone]?.current, current.value == challenge {
            retireCurrent(of: phone, because: .alreadyUsed)
            let age = now.timeIntervalSince(current.issuedAt)
            // A negative age means the station's clock went backwards: refuse (fail secure).
            guard age >= 0, age <= Self.lifetime else {
                throw ChallengeError.expired
            }
            return
        }
        // 2. A challenge issued to another phone has leaked: that phone's copy is used up too.
        if let owner = phones.first(where: { $0.key != phone && $0.value.knows(challenge) })?.key {
            if phones[owner]?.current?.value == challenge {
                retireCurrent(of: owner, because: .alreadyUsed)
            }
            throw ChallengeError.issuedToAnotherPhone
        }
        // 3. One of this phone's old challenges: say why it no longer works.
        if let old = phones[phone]?.retired.last(where: { $0.value == challenge }) {
            throw old.reason
        }
        throw ChallengeError.unknown
    }

    private mutating func retireCurrent(of phone: Data, because reason: ChallengeError) {
        guard var state = phones[phone], let current = state.current else {
            return
        }
        state.current = nil
        state.retired.append(Retired(value: current.value, reason: reason))
        if state.retired.count > Self.retiredMemory {
            state.retired.removeFirst(state.retired.count - Self.retiredMemory)
        }
        phones[phone] = state
    }

    private struct Issued: Sendable {
        let value: Data
        let issuedAt: Date
    }

    private struct Retired: Sendable {
        let value: Data
        /// Why it can't be used any more: `.alreadyUsed` or `.replaced`.
        let reason: ChallengeError
    }

    private struct PhoneChallenges: Sendable {
        /// The one challenge this phone may use next.
        var current: Issued?
        /// Its last few old challenges, oldest first.
        var retired: [Retired] = []

        func knows(_ challenge: Data) -> Bool {
            current?.value == challenge || retired.contains { $0.value == challenge }
        }
    }
}

public enum ChallengeError: Error, Equatable, Sendable {
    /// The scan carries no challenge.
    case missing
    /// This station never issued it, or has forgotten it (restart, or many newer challenges since).
    case unknown
    /// It was issued more than 5 minutes ago, or the station's clock went backwards.
    case expired
    /// A scan already presented it: a challenge works only once.
    case alreadyUsed
    /// A newer challenge was issued to the same phone, which cancels this one.
    case replaced
    /// It was issued to another phone.
    case issuedToAnotherPhone
}
