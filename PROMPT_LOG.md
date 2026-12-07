# Prompt log

One entry per AI session: what we asked, what we kept, and who reviewed it.
Never paste secrets (keys, passwords, tokens) into an AI tool.

## 2026-11-23: project plan and teacher pitch

- Who:
- Tool: Claude (claude.ai)
- Asked: a step-by-step plan for the QR rounds project (J1 to J5), then an explanation
  of the project for the teacher, in English and French.
- Kept: the plan and the pitch text.
- Reviewed by:

## 2026-11-23: repository starter

- Who:
- Tool: Claude (claude.ai)
- Asked: a small starting point for the GitHub repository.
- Kept: README, team rules, PR template, J1/J2 templates, and the first feature in `Core/`
  (signed checkpoint QR codes, ECDSA P-256 with CryptoKit) with 5 unit tests.
- Reviewed by: (everyone must be able to explain `CheckpointCode.swift` before the defense)

## 2026-11-23: signed scan reports and replay protection

- Who:
- Tool: Claude Code
- Asked: signed scan reports (phone side), replay protection (timestamp, nonce, counter) and the
  station's scan verifier in `Core/`, with tests; then remove each check one at a time to prove a
  test fails; update J1, J2 and the README.
- Produced: `ScanReport.swift`, `ReplayGuard.swift`, `ScanVerifier.swift` and 19 new unit tests
  (24 in total), plus the doc updates. The tests were run on Linux, with swift-crypto (Apple's
  open-source version of the CryptoKit API) standing in for CryptoKit: run `swift test` on a Mac
  before merging.
- Reviewed by:

## 2026-12-07: build plan, phase 1 (scan rules)

- Who:
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 1" (the plan is in the repo, word for word).
- Produced, in `Core/`: checkpoint serials and zones, validated when created and when read from a QR code
  (`Checkpoint.swift`); the station's checkpoint registry (`CheckpointRegistry.swift`); one-time scan challenges
  (`ScanChallenges.swift`); the haversine distance (`GeoDistance.swift`); one helper for random bytes
  (`SecureRandom.swift`) and one for hex (`Hex.swift`); scan reports version 2 with the challenge, and the
  station's checks in the plan's order, with a sentence for each new refusal (`ScanReport.swift`,
  `ScanVerifier.swift`). 74 new tests (98 in total). Mutation check: every new check removed one at a time,
  41 mutants, 41 caught by at least one failing test. Docs: J1 (Spoofing row), J2 (rows and check order),
  README (team of 5, progress), pull request template (slides 9 and 10).
- What went wrong, and how it was fixed:
  - This Windows/WSL machine has no Swift compiler, and CryptoKit only exists on Apple systems. We chose to
    run the tests in the official Swift Docker image (6.4.3), with swift-crypto 5.1.2 (Apple's open-source
    version of the CryptoKit API) standing in for CryptoKit, in a throwaway folder outside the repo. This
    bends the plan's "no installs, no third-party packages" rule for testing only: the repo stays Apple-only.
    Run `swift test` on a Mac before merging. APIs were checked in swift-crypto's source, not in Apple's SDK
    headers (no Xcode here): the Mac build is the final check.
  - Zone check: a numerical test before coding showed that with `asin(√h)` the rounding error above 1 is
    invisible (the square root rounds back to 1), so a guard against it could not be tested. Switched to the
    textbook `2·atan2(√h, √(1−h))` form, where 476 of 12,593 opposite-point pairs give NaN without the cap;
    the cap is now there and tested.
  - A point built exactly on the edge of a zone came out 1e-10 m outside it: added 1 mm of slack, tested
    with the smallest zone (5 m).
  - Swift 6.4's new build system printed nothing on incremental builds, so the first "no compiler warnings"
    check proved nothing. A forced full rebuild showed 0 warnings.
  - While writing J2, found that the station hashed a scan report of any size before refusing it: added a
    4 KB limit, checked before the signature, with tests.
  - Design choices to review: both check-3 parts (replay and challenge) always run and keep their state,
    and the replay reason is reported first; reports moved to version 2; "no control characters" also
    refuses invisible formatting characters (Cf, Zl, Zp) and blank names, and names are capped at 240 bytes;
    the 5-minute challenge lifetime is a constant, not a setting.
- Our comments (what we checked, changed or rejected):
- Reviewed by:

## 2026-12-07: build plan, phase 2 (secure link)

- Who:
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 2", then "do phase 2". Phase 1's pull request (#2)
  had been merged in the meantime, so we chose: one branch and one pull request per phase, from `main`
  (`feature/secure-link` for this phase).
- Produced, in `Core/` (pure code, no networking):
  - `Frame.swift` and `BigEndian.swift`: frames with a 4-byte big-endian length, 64 KiB at most, refused
    from the header.
  - `NameRules.swift`: the name rules, now shared by checkpoints, guards and the station's Bonjour name.
  - `PairingCode.swift`, `PairingOffers.swift`, `PairedGuards.swift`: the pairing QR code (`QRR1P.`),
    its HMAC proof, one attempt per code, and the station's list of paired phones.
  - `Handshake.swift`: the two hellos, the transcript hash, HKDF-SHA256 key schedule, comparison code,
    the guard's identity message.
  - `SecureChannel.swift`: AES-256-GCM channel (nonce = message number, transcript as additional data)
    and the signed station messages.
  - `PhoneLink.swift`, `StationLink.swift`: the two state machines (bytes in; send, show or close out),
    with the limits (16 connections, 10 s handshake, 2 min approval, one scan in flight).
  - `LinkError.swift`: every reason a connection closes, with a sentence.
  - 89 new tests (187 in total), including a full in-memory run and every attack of the plan
    (`SecureLinkTests.swift`), and a test that rebuilds every construction from the docs.
  - Docs: J1 (Spoofing: fake Mac and unknown phones; Tampering in transit; Information disclosure in
    transit; Denial of service), J2 (rows for pairing, handshake, channel and limits; a "Secure link"
    section with a message diagram, the message formats, the order of checks and the known limits),
    README (progress).
- Tests: run on Linux in the Docker harness, as in phase 1 (swift-crypto standing in for CryptoKit, for
  testing only): **run `cd Core && swift test` on a Mac before merging.**
- Mutation check: every new check removed or weakened one at a time, 85 mutants: 84 caught by at least one
  failing test. The one left (the 400-character cap on a pairing code's text) changes nothing you can see:
  no valid code is longer than about 220 characters, so every longer text is also refused by a later check;
  the cap only spares the work of splitting and decoding a huge text. The 36 mutants of phase 1 were run
  again: all caught.
- What went wrong, and how it was fixed:
  - The station first computed the guard's signature check before the cheap checks (unknown phone,
    pairing code). Moved it last, so a stranger can't make the station verify signatures for free.
  - While writing the mutants, found three things no test could catch: removing a label from both the
    signer and the verifier, a station message's time not covered by its signature, and "approved" or
    "rejected" with a body. Added tests first (`testConstructionsAreTheDocumentedOnes` and two checks in
    `SecureChannelTests`).
  - A test file did not compile (one parenthesis too many in two nested calls): fixed by naming the values.
  - Found while writing the tests: if the "approved" message is lost, the station has registered the
    phone but the phone doesn't know. Not fixed in Core: written in J2 "Known limits", for the phone app
    (phase 4) to handle.
- Design choices to review: listed in the pull request ("Decisions to check").
- Our comments (what we checked, changed or rejected):
- Reviewed by:

## 2026-12-07: build plan, phase 3 (Mac app, station)

- Who:
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 3", then, word for word: "when you finish phase 2
  and create the pr do phase 3 and then do the pr and then after you finish phase 3 do phase 4 and open the
  pr" and "i need you to the max bcs i dont have access to a mac untill im in class and thats not happening
  nytime soon so when i ahve acces to th mac at least everyhtign is done".
- Deviation from the plan, agreed in the conversation: the plan says to stop until the Xcode project exists.
  With no Mac, all the station's logic went into Core (tested), and the app's SwiftUI code was written
  **without ever being compiled**, with a click-by-click Xcode guide (`Station-macOS/SETUP.md`) and a
  manual test list (`Station-macOS/MANUAL-TESTS.md`). The pull request says so at the top.
- Branch `feature/station-app`, made from `feature/secure-link` because phase 2's pull request (#5) was not
  merged yet: this pull request depends on it.
- Produced, in `Core/`:
  - `StationController.swift`: the whole station without screens or network (link, log, round, alerts,
    pairings waiting for approval, backup contents, the guard's rights: export, rename, delete).
  - `StationLog.swift`, `Round.swift`, `StationAlert.swift`, `ScanEvidence.swift`, `KeyFingerprint.swift`:
    the round log with the evidence of every accepted scan, rounds with a time limit, alerts, checking
    the evidence again, key fingerprints.
  - `StationBackup.swift`, `BackupFile.swift`: the encrypted backup (AES-256-GCM, header as additional
    data, never overwriting a file it can't read), and `Codable` checks when the checkpoints, the paired
    phones and the log are read back.
  - Changes to phase 2's `StationLink`: every closed connection says why; closing the pairing screen
    retires its code; the replay counters survive a restart (only for phones still paired).
  - The zone the supervisor types (a point or a comma for decimals, nothing else), and the guards still
    named in the log after their phone was revoked.
  - 45 new tests (232 in total).
- Produced, in `Station-macOS/` (never built): the app (`AppSources/`: model, Keychain, network,
  notifications, QR codes, PDF, 8 screens), `README.md`, `SETUP.md`, `MANUAL-TESTS.md`.
- Docs: J1 (Repudiation: stored evidence, saved before the answer; Tampering: encrypted backup; GPS
  positions and names in logs and notifications; Denial of service: refusals counted, not flooded), J2
  (component diagram, three crypto rows, a "Station app" section: components, order of events, startup,
  limits, known limits), README.
- Taken from the teammate's branch `docs/privacy-gdpr` (not merged, not edited): the 60-day retention,
  the guard's rights (export, correct, delete), unpairing. The Mac's local network text in `SETUP.md` is a
  proposal for that teammate to confirm: their file only has the iPhone's texts.
- Tests: run on Linux in the Docker harness, as in phases 1 and 2 (swift-crypto standing in for
  CryptoKit, for testing only): **run `cd Core && swift test` on a Mac before merging.** The app's files
  were only checked for syntax (`swiftc -parse` on Linux; SwiftUI can't be type-checked there).
- Mutation check: 90 mutants on phase 3's checks, plus 15 of phase 2's station checks again (its code
  changed): 102 of 105 caught by at least one failing test. Left: the backup store's own size check (the
  file is refused anyway, after being read); the atomic write (a unit test can't crash mid-write); a
  check that a typed number has one decimal separator, which nothing caught because `Double` already
  refuses "1.2.3", so it was deleted.
- What went wrong, and how it was fixed:
  - The first test run had 12 failures: phase 2's tests expected the old action lists (the station now
    says why it closed each connection), and a test passed a reversed collection to `JSONSerialization`.
    Fixed the tests; no code was wrong.
  - Mutation check: one mutant first called a function that doesn't exist, and another changed nothing
    as written; both rewritten. "Counters of unknown phones restored after a restart" was not caught by
    any test: added one.
  - A new test called an internal function the tests can't see; it now goes through the public one.
  - Found while re-reading the unbuilt app: after an unreadable backup, the app kept the store's state
    from before loading, so "Start a new station" would have failed. Also, a station whose backup file
    was deleted (keys still there) would have started empty without a word. Both fixed before the commit:
    the second now stops the station with the reason.
  - Found while writing the app: a scan the phone was told is accepted could be lost if the Mac crashed
    in the next second. Added to Core: the station saves before answering, and sends no answer if the save
    fails (tested).
  - Apple's capability chart didn't show whether a free Apple ID can use Keychain Sharing on macOS (the
    checkmarks didn't come through). `SETUP.md` says what to do in both cases.
- Design choices to review: listed in the pull request ("Decisions to check").
- Our comments (what we checked, changed or rejected):
- Reviewed by:
