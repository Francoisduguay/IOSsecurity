import XCTest
import QRRoundsCore

/// Station side: one-time scan challenges (challenge-response, slide 18).
final class ScanChallengesTests: XCTestCase {
    /// Stand-ins for two phones' public keys.
    private let phoneA = Data(repeating: 0xA1, count: 65)
    private let phoneB = Data(repeating: 0xB2, count: 65)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func assertRefused(_ challenges: inout ScanChallenges, _ challenge: Data?, from phone: Data,
                               at time: Date? = nil, _ expected: ChallengeError,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try challenges.redeem(challenge, from: phone, now: time ?? now),
                             file: file, line: line) { error in
            XCTAssertEqual(error as? ChallengeError, expected, file: file, line: line)
        }
    }

    func testChallengesAre16RandomBytes() {
        var challenges = ScanChallenges()
        let first = challenges.issue(to: phoneA, now: now)
        let second = challenges.issue(to: phoneA, now: now)
        let other = challenges.issue(to: phoneB, now: now)
        XCTAssertEqual(first.count, 16)
        XCTAssertEqual(Set([first, second, other]).count, 3)
        XCTAssertEqual(ScanChallenges.lifetime, 300)
    }

    func testChallengeWorksOnlyOnce() throws {
        var challenges = ScanChallenges()
        let challenge = challenges.issue(to: phoneA, now: now)
        XCTAssertNoThrow(try challenges.redeem(challenge, from: phoneA, now: now))
        assertRefused(&challenges, challenge, from: phoneA, .alreadyUsed)
    }

    func testMissingChallengeIsRefused() {
        var challenges = ScanChallenges()
        _ = challenges.issue(to: phoneA, now: now)
        assertRefused(&challenges, nil, from: phoneA, .missing)
    }

    /// A made-up challenge is refused, and does not use up the phone's real one.
    func testUnknownChallengeIsRefused() throws {
        var challenges = ScanChallenges()
        let real = challenges.issue(to: phoneA, now: now)
        assertRefused(&challenges, Data(repeating: 7, count: 16), from: phoneA, .unknown)
        assertRefused(&challenges, Data(repeating: 7, count: 16), from: phoneB, .unknown)
        XCTAssertNoThrow(try challenges.redeem(real, from: phoneA, now: now))
    }

    /// Valid for exactly 5 minutes: at 300 s it still works, just after it does not.
    func testChallengeExpiresAfterFiveMinutes() throws {
        var challenges = ScanChallenges()
        let onTime = challenges.issue(to: phoneA, now: now)
        XCTAssertNoThrow(try challenges.redeem(onTime, from: phoneA, now: now.addingTimeInterval(300)))

        let late = challenges.issue(to: phoneA, now: now)
        assertRefused(&challenges, late, from: phoneA, at: now.addingTimeInterval(300.001), .expired)
        // Presented once, so used up: it does not come back.
        assertRefused(&challenges, late, from: phoneA, at: now, .alreadyUsed)
    }

    /// Fail secure: if the station's clock goes backwards, the challenge's age can't be trusted.
    func testStationClockGoingBackwardsExpiresTheChallenge() {
        var challenges = ScanChallenges()
        let challenge = challenges.issue(to: phoneA, now: now)
        assertRefused(&challenges, challenge, from: phoneA, at: now.addingTimeInterval(-1), .expired)
    }

    /// A challenge sent to phone B and used by phone A has leaked: refused, and cancelled for B too.
    func testChallengeOfAnotherPhoneIsRefused() {
        var challenges = ScanChallenges()
        _ = challenges.issue(to: phoneA, now: now)
        let challengeOfB = challenges.issue(to: phoneB, now: now)
        assertRefused(&challenges, challengeOfB, from: phoneA, .issuedToAnotherPhone)
        assertRefused(&challenges, challengeOfB, from: phoneB, .alreadyUsed)
    }

    /// Even once phone B has used it, phone A's attempt is reported as another phone's challenge.
    func testUsedChallengeOfAnotherPhoneIsRefused() throws {
        var challenges = ScanChallenges()
        let challengeOfB = challenges.issue(to: phoneB, now: now)
        try challenges.redeem(challengeOfB, from: phoneB, now: now)
        assertRefused(&challenges, challengeOfB, from: phoneA, .issuedToAnotherPhone)
    }

    /// One outstanding challenge per phone: a new one cancels the old one.
    func testNewChallengeReplacesTheOldOne() throws {
        var challenges = ScanChallenges()
        let old = challenges.issue(to: phoneA, now: now)
        let new = challenges.issue(to: phoneA, now: now)
        assertRefused(&challenges, old, from: phoneA, .replaced)
        XCTAssertNoThrow(try challenges.redeem(new, from: phoneA, now: now))
    }

    /// Memory stays bounded however many challenges are issued, and forgotten ones are still refused.
    func testMemoryStaysBounded() {
        var challenges = ScanChallenges()
        let first = challenges.issue(to: phoneA, now: now)
        for _ in 0..<100 {
            _ = challenges.issue(to: phoneA, now: now)
        }
        XCTAssertEqual(challenges.rememberedCount, 1 + ScanChallenges.retiredMemory)
        assertRefused(&challenges, first, from: phoneA, .unknown)
    }
}
