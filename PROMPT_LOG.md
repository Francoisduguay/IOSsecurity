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
