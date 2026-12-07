import Foundation
import CryptoKit

/// Station side: the pairing code on screen, and a short memory of the old ones.
///
/// Rules (plan, phase 2): a code works for 5 minutes and for ONE pairing attempt, whatever the
/// result of that attempt; after it, the station shows a new code. So a photographed code is worth
/// one try at most, and only for 5 minutes.
struct PairingOffers {
    /// How many old codes are remembered, only to explain a refusal ("already used", "expired").
    /// Older ones are forgotten, then refused as wrong: memory stays bounded.
    static let retiredMemory = 8

    /// The code that works now, if one was made.
    private(set) var current: PairingCode?
    private var retired: [Retired] = []

    private struct Retired {
        let secret: Data
        /// Why it no longer works: `.pairingCodeUsed` or `.pairingCodeExpired`.
        let reason: LinkError
    }

    /// The code to show: the current one, or a new one if there is none, or it has expired.
    mutating func code(stationKey: P256.Signing.PublicKey, serviceName: String, now: Date) -> PairingCode {
        if let current, now <= current.expiresAt {
            return current
        }
        retireCurrent(because: .pairingCodeExpired)
        let code = PairingCode(stationKey: stationKey, serviceName: serviceName,
                               secret: SecureRandom.bytes(PairingCode.secretSize), expiresAt: PairingCode.expiry(from: now))
        current = code
        return code
    }

    /// The supervisor closed the pairing screen: the code on it stops working at once, so a code
    /// is only good while it is on screen (and 5 minutes at most).
    mutating func cancel() {
        retireCurrent(because: .pairingClosed)
    }

    /// Checks the proof a phone sent with its pairing request, or throws `LinkError`.
    ///
    /// The current code is used up by the attempt, whatever its result: one code, one try.
    mutating func redeem(_ proof: Data, transcript: Data, guardKey: Data, now: Date) throws {
        let attempted = current
        retireCurrent(because: .pairingCodeUsed)
        if let attempted,
           PairingProof.isValid(proof, secret: attempted.secret, transcript: transcript, guardKey: guardKey) {
            guard now <= attempted.expiresAt else {
                throw LinkError.pairingCodeExpired
            }
            return
        }
        // Not the current code: say why if it is an old one.
        if let old = retired.last(where: {
            PairingProof.isValid(proof, secret: $0.secret, transcript: transcript, guardKey: guardKey)
        }) {
            throw old.reason
        }
        throw LinkError.wrongPairingCode
    }

    private mutating func retireCurrent(because reason: LinkError) {
        guard let code = current else {
            return
        }
        current = nil
        retired.append(Retired(secret: code.secret, reason: reason))
        if retired.count > Self.retiredMemory {
            retired.removeFirst(retired.count - Self.retiredMemory)
        }
    }
}
