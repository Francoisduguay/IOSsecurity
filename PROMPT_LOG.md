# Prompt log

One entry per AI session: what we asked, what we kept, and who reviewed it.
Never paste secrets (keys, passwords, tokens) into an AI tool.

## 2026-11-23: project plan and teacher pitch

- Who: Yahya Hijazi
- Tool: Claude (claude.ai)
- Asked: a step-by-step plan for the QR rounds project (J1 to J5), then an explanation
  of the project for the teacher, in English and French.
- Kept: the plan and the pitch text.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-11-23: repository starter

- Who: Yahya Hijazi
- Tool: Claude (claude.ai)
- Asked: a small starting point for the GitHub repository.
- Kept: README, team rules, PR template, J1/J2 templates, and the first feature in `Core/`
  (signed checkpoint QR codes, ECDSA P-256 with CryptoKit) with 5 unit tests.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-11-23: signed scan reports and replay protection

- Who: Yahya Hijazi
- Tool: Claude Code
- Asked: signed scan reports (phone side), replay protection (timestamp, nonce, counter) and the
  station's scan verifier in `Core/`, with tests; then remove each check one at a time to prove a
  test fails; update J1, J2 and the README.
- Produced: `ScanReport.swift`, `ReplayGuard.swift`, `ScanVerifier.swift` and 19 new unit tests
  (24 in total), plus the doc updates. The tests were run on Linux, with swift-crypto (Apple's
  open-source version of the CryptoKit API) standing in for CryptoKit: run `swift test` on a Mac
  before merging.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-12-07: build plan, phase 1 (scan rules)

- Who: Yahya Hijazi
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
- Our comments (what we checked, changed or rejected): the Docker harness was kept for tests only; nothing
  of it is in the repo. Since then the same tests pass on macOS with Apple's CryptoKit (257 tests,
  2026-12-09), so the Linux run hid nothing. The order of the station's six checks is tested
  (`testChecksRunInOrder`) and explained in J2.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-12-07: build plan, phase 2 (secure link)

- Who: Yahya Hijazi
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 2".
- Branch `feature/secure-link`, from `main`: one branch and one pull request per phase.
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
  testing only): **`cd Core && swift test` still has to run on a Mac.**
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
- Our comments (what we checked, changed or rejected): kept the 400-character cap that no test catches:
  it costs nothing and stops a huge text early. The lost "approved" message left open here is handled
  in phase 4: the phone shows "The station's answer was lost", with "Check with the station" and "Pair
  again". The tests pass on macOS (2026-12-09).
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-12-07: build plan, phase 3 (Mac app, station)

- Who: Yahya Hijazi
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 3".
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
  CryptoKit, for testing only): **`cd Core && swift test` still has to run on a Mac.** The app's files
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
- Our comments (what we checked, changed or rejected): the first build on a Mac (2026-12-08) found two
  problems the Linux checks couldn't: a Swift exclusivity error in `StationLink.swift` and a missing
  `import Combine` (both fixed, entries below). With the guard app in the iPhone Simulator
  (2026-12-09), pairing, an accepted scan and a completed round worked. On 2026-12-14, removed a space
  at the start of the station's local network permission text.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-12-07: build plan, phase 4 (iPhone app, guard)

- Who: Yahya Hijazi
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 4".
- Deviation from the plan, as in phase 3: no Mac, so all the phone's logic went into Core (tested), and
  the app's code was written **without ever being compiled**, with a click-by-click Xcode guide
  (`Guard-iOS/SETUP.md`) and a manual test list (`Guard-iOS/MANUAL-TESTS.md`). The pull request says so
  at the top.
- Branch `feature/guard-app`, made from `feature/station-app` because #6 (phase 3) and #5 (phase 2) are
  not merged yet: this pull request depends on them.
- Produced, in `Core/`:
  - `GuardController.swift`: the whole phone without screens, camera, GPS or network: pairing (saved only
    once approved), reconnecting after any error with a new handshake (2, 4, 8, 16, then 30 s), no retry
    on its own after a cancelled Face ID or a refusal by the station, one scan at a time in a fixed order
    (code checked with the pinned station key before GPS and Face ID; no position at a zone, nothing
    sent; counter saved before the scan leaves), time limits (15 s to connect, 10 s for a scan's answer).
    `GuardStore` and `GuardPairing` (checked again when read back).
  - `PhoneLink.identitySent`: whether the station has checked this phone (a close right after it is a
    refusal, unless the station's 10 seconds had run out).
  - 25 new tests (257 in total): `GuardControllerTests` (with an in-memory network and a real
    `StationController`), one in `SecureLinkTests`.
- Produced, in `Guard-iOS/` (never built): the app (`AppSources/`: model, engine on one serial queue,
  Secure Enclave key with Face ID, Keychain store, one GPS reading per scan, camera, privacy manifest,
  7 screens), `Info.plist` (permission texts, Bonjour service, display name), `README.md`, `SETUP.md`,
  `MANUAL-TESTS.md`.
- Station (`Station-macOS/`): in Debug builds only, each QR code's text under it, to paste into the
  iPhone Simulator (no camera there); a Release check in its manual tests (A8). Two texts said a
  checkpoint without a zone gets no position from the phone: it does, and the station records it.
- Docs: J1 (Elevation of privilege: Face ID can't be skipped; Repudiation, Tampering, Information
  disclosure on the phone; a Denial of service row for the phone), J2 (diagram, the Secure Enclave row, a
  "Guard app" section: components, a scan in order and why, connections, permissions, limits, known
  limits), README.
- Taken from the teammates' files (not edited): `docs/privacy-gdpr.md` (merged in #3): the consent text
  (section 7) and the four permission texts (section 8), word for word. `docs/audit/checklist.md` (#4): its
  MASVS check numbers, cited in J1 and in the privacy manifest. Differences found are listed
  in the pull request (the guard's name is typed on the phone and kept there; the doc says on the station
  only).
- Tests: run on Linux in the Docker harness (swift-crypto standing in for CryptoKit, for testing only):
  **`cd Core && swift test` still has to run on a Mac.** The app's files were only checked for syntax
  (`swiftc -parse` on Linux; SwiftUI and the Apple frameworks can't be type-checked there).
- Mutation check: 33 mutants on phase 4's checks. 31 caught by a failing test, 1 by a crash (without the
  counter's upper-bound check, the addition overflows and traps), 1 left: the saved station key's length
  check (65 bytes), which swift-crypto makes redundant by refusing other lengths itself. Kept: Apple's
  CryptoKit is another implementation and may accept other forms (the compressed one); on a Mac, the
  test's compressed-key case would catch that.
- What went wrong, and how it was fixed:
  - The comparison code shows when the phone's identity leaves, so a test reusing a pairing code got
    "answer lost" instead of "refused". The controller couldn't tell a refusal from a lost connection:
    added `PhoneLink.identitySent`, and rewrote the test.
  - A Face ID slower than the station's 10 seconds was first taken for a refusal (the phone would have
    stopped trying). Fixed with the handshake's start time; tested.
  - A compiler warning in the error sentences (a cast that always succeeds): replaced with a switch. A
    `try!` slipped into a test: removed. An exclusive-access compile error (the clock read while the
    pending scan was changed): fixed.
  - Mutation check: one snippet matched twice and two were outdated after a change: rewritten, all rerun.
  - Found while re-reading the unbuilt app (no compiler): a checkpoint's "has a zone" flag could reach the
    screen after the request for a position (it now travels with the request); an old engine could still
    update the screen after unpairing (engine numbers); declining the consent screen opened it again in a
    loop; bold text didn't show (`**` only works in one string literal); constants of a main-actor class
    used off the main actor; `NavigationView` replaced by `NavigationStack` (iOS 16).
  - Found while writing the manual tests: a scan the station never answers (a connection dead without a
    sound) left the phone waiting for good, with "Scan checkpoint" greyed out. Added the 10-second limit
    in Core, with a test and a mutant. Also: without a display name, iOS would have shown "QRRoundsGuard"
    while the app's texts say "Settings › QR Rounds"; and the guide said deleting the app deletes its
    Keychain items, which iOS doesn't promise.
  - Apple's documentation pages came back almost empty through the web fetch: the Secure Enclave key's
    initializers, `dataRepresentation` and the privacy manifest keys were checked in Apple's
    documentation data (JSON) instead.
- Design choices to review: listed in the pull request ("Decisions to check").
- Our comments (what we checked, changed or rejected): the app needed explicit imports to build for the
  Simulator (entries below). Pairing and an accepted scan worked with the station on 2026-12-09. The
  Xcode project also targeted iPad: made iPhone-only on 2026-12-14, as the setup guide says. Face ID,
  the camera, the Secure Enclave and GPS zones still have to be tried on a real iPhone
  (`Guard-iOS/MANUAL-TESTS.md`, part B).
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-12-08: first macOS build, Swift exclusivity fix

- Who: Sunny Soyer
- Tool: Codex
- Asked: help start the cloned project and diagnose the Swift 6.1.2 compiler error about
  overlapping accesses to `self.sessions` in `StationLink.swift`.
- Kept: evaluate the approval timestamp before mutating the session state, so reading
  the stored clock closure does not overlap the dictionary mutation.
- Validation: `swift build` passes. `swift test` compiles the Core sources after the fix,
  but test compilation is blocked by `no such module 'XCTest'` with the active Command
  Line Tools installation. Xcode 26.3 is installed; rerunning with its `DEVELOPER_DIR`
  stops because the Xcode license has not yet been accepted. Review and accept the
  license, select Xcode, and rerun the tests before merging.
- Reviewed by: Yahya Hijazi, Jesy Crouvisier, Francois Duguay, Maria Khvatova

## 2026-12-08: first Station app build, Combine import

- Who: Sunny Soyer
- Tool: Codex
- Asked: diagnose StationModel's ObservableObject conformance and @Published errors,
  alongside Xcode's development-team signing error.
- Kept: explicit `import Combine` in the StationModel source moved into the Xcode project.
- Validation: the user reports all 257 Core tests passing after Xcode setup. The Station
  Debug app builds with `CODE_SIGNING_ALLOWED=NO`, independently of account signing;
  one existing ViewSupport warning remains about an always-successful conditional cast.
  This compilation check does not validate app startup or Keychain permissions.
  A subsequent signed build no longer reports a missing development team, but fails
  at CodeSign on `__preview.dylib` with `errSecInternalComponent`. Retry from Xcode
  interactively and inspect any Keychain authorization prompt before further diagnosis.
- Reviewed by: Yahya Hijazi, Jesy Crouvisier, Francois Duguay, Maria Khvatova

## 2026-12-08: first Guard simulator build, explicit imports

- Who: Sunny Soyer
- Tool: Codex
- Asked: fix GuardModel and LocationReader ObservableObject/@Published compilation errors.
- Kept: explicit `import Combine` in GuardModel.swift and LocationReader.swift. The first
  simulator build then found missing CoreLocation visibility for denied/restricted
  authorization cases in Views/RoundView.swift; added `import CoreLocation` there.
- Validation: Debug build for generic iOS Simulator succeeds (xcodebuild exit code 0)
  with `CODE_SIGNING_ALLOWED=NO`, for both simulator architectures. No app launch,
  pairing, physical-device Face ID or end-to-end scan was verified in this step.
- Reviewed by: Yahya Hijazi, Jesy Crouvisier, Francois Duguay, Maria Khvatova

## 2026-12-08: shared workspace for Station and Guard

- Who: Sunny Soyer
- Tool: Codex
- Asked: fix Xcode's "Couldn't load Core because it is already opened from another
  project or workspace" and the resulting missing QRRoundsCore product error.
- Kept: root IOSsecurity.xcworkspace referencing both existing application projects,
  plus instructions in README to open this workspace and switch schemes.
  Existing relative package references and project signing settings are unchanged.
- Validation: Debug builds from the workspace succeed for QRRoundsStation on macOS
  arm64 and QRRoundsGuard on generic iOS Simulator, with CODE_SIGNING_ALLOWED=NO.
  One existing ViewSupport conditional-cast warning remains in Station.
  Interactive Xcode launch and end-to-end pairing/scanning remain to be checked.
- Reviewed by: Yahya Hijazi, Jesy Crouvisier, Francois Duguay, Maria Khvatova

## 2026-12-09: share the working Xcode setup with the team

- Who: Sunny Soyer
- Tool: Codex
- Asked: prepare the local Xcode changes for classmates, then explicitly push them.
- Kept: both included app projects and source moves, the shared workspace, explicit
  module imports, the StationLink exclusivity fix, shared app schemes and setup docs.
  Per-user Xcode data remains ignored; each developer selects their own signing team.
- Observed by the user: Simulator pairing, an accepted checkpoint scan and a completed
  round, shown in screenshots on 9 December. Core's 257 tests passed on macOS.
- Validation before publication: exported only staged files to a clean temporary
  directory. All 257 Core tests passed there, and both shared schemes built from
  the workspace (macOS arm64 and generic iOS Simulator, CODE_SIGNING_ALLOWED=NO).
  All original application source files are present in their new locations.
- Publication: use a codex branch and pull request for another team member's review.
  The physical-device security checks and full manual suite remain outstanding.
- Reviewed by: Yahya Hijazi, Jesy Crouvisier, Francois Duguay, Maria Khvatova

## 2026-12-14: build plan, phase 5 (security dossier and demo)

- Who: Yahya Hijazi
- Tool: Claude Code
- Prompt: "docs/prompts/2026-12-07-build-plan.md, phase 5".
- Produced:
  - `docs/J1-scope-and-stride.md`: the out-of-scope list; two new rows (a stolen phone, GPS faked on a
    jailbroken phone); a residual risks table; the rows' app paths updated after the move into the Xcode
    projects.
  - `docs/J2-architecture.md`: four diagrams (architecture, pairing, connection handshake, one scan); the
    crypto table with "where in the code" and "test that proves it"; sections on the known constructions
    followed (slide 16), defense in depth (slide 15) and data protection (slide 19).
  - `docs/requirements.md`: each requirement of the brief, where it is met, the test, and a status.
  - `docs/demo-runbook.md`: preparation, the demo script (a normal round, then the attacks that must be
    refused), what to do if something fails, and who presents what (names left empty).
  - README: how to build and run both apps, on a real iPhone too, and how to run the tests.
- Tests: no Core code changed. `cd Core && swift test` on Linux (Docker, swift-crypto): 257 tests, 0
  failures. No new security check, so no mutation check.
- What went wrong, and how it was fixed:
  - Two sentences were removed while checking them against the code and the docs: that guards are told
    not to enroll anyone else's face (no document says so), and that the station asks for local network
    access only (it also asks for notifications).
  - Slide 19 is only partly met on the station: its backup has no file protection class (the app
    encrypts it itself), and the supervisor can copy text with no expiry. Written as "Partly" in
    `docs/requirements.md` and as a known limit in J1 and J2; the code was not changed.
  - The demo runbook's test filters must keep `\|` inside table cells, or GitHub splits the tables.
- Our comments (what we checked, changed or rejected): every test name and file path cited in the four
  documents was checked to exist; every label and sentence quoted in the demo runbook was found in the
  apps' code; every link and section anchor resolves.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer

## 2026-12-15: station pairing code replaced while on screen

- Who: Yahya Hijazi
- Tool: Claude Code
- Asked: keep the station's pairing QR code the same while it is on screen (it changed several times
  within its 5 minutes).
- Found: Core keeps the same code until it is used or its 5 minutes are over (checked with a throwaway
  test: 299 one-second ticks, same code; a new one after expiry). In the Mac app, the pairing screen
  retired its code in `onDisappear`, which SwiftUI may also call when it redraws the window.
- Changed: the code is now retired when the supervisor picks another screen in the sidebar, or closes
  the window (`ContentView.swift`); the pairing screen only asks for the code, which returns the same one
  while it works (`PairingView.swift`). New steps in `Station-macOS/MANUAL-TESTS.md` A4: the code stays the
  same while nobody uses it, and changes after a phone has connected with it (one code, one try).
- Tests: Core, 257 tests, 0 failures (Linux). The two views pass a syntax check only: build the station
  in Xcode and run A4 on a Mac.
- Our comments (what we checked, changed or rejected): a code that changes right after a phone connects
  with it is on purpose (one code, one try) and was kept.
- Reviewed by: Jesy Crouvisier, Francois Duguay, Maria Khvatova, Sunny Soyer
