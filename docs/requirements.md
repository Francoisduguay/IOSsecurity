# Requirements: where each one is met

This file takes every requirement of the teacher's brief, as listed in section 1 of
`docs/prompts/2026-12-07-build-plan.md`, and says where it is met, which test proves it, and how far it
goes. One table per group, with the slide numbers of the brief. Test names are XCTest methods in
`Core/Tests/QRRoundsCoreTests/`. Core's 257 tests pass on macOS (run on 2026-12-09) and on Linux. A
"manual test" is a numbered step in `Guard-iOS/MANUAL-TESTS.md` or `Station-macOS/MANUAL-TESTS.md`.
Both apps build in Xcode. In the iOS Simulator, pairing, an accepted scan and a completed round worked
on 2026-12-09. Status is one of: **Done**; **Done, real iPhone test planned**, meaning built and tested
in the Simulator only (Face ID, the camera, the Secure Enclave and GPS zones have not been tried on a
real iPhone yet); **Partly**; **Not done**. The guard app's sources are in
`Guard-iOS/QRRoundsGuard/QRRoundsGuard/`, the station's in `Station-macOS/QRRoundsStation/QRRoundsStation/`,
and Core's in `Core/Sources/QRRoundsCore/`. Pull requests: #1 signed scans, #2 phase 1, #3 privacy doc,
#4 audit docs, #5 phase 2 (secure link), #6 phase 3 (station), #7 phase 4 (guard app), #9 Xcode projects.

## 1. Architecture (slide 5)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| The iPhone is the sensor: camera, GPS, Face ID, keys in the Secure Enclave | `Guard-iOS/QRRoundsGuard/QRRoundsGuard/`: `QRScannerView.swift`, `LocationReader.swift`, `GuardKeys.swift`. The logic is in `Core/Sources/QRRoundsCore/GuardController.swift`. J2, Guard app (phase 4); PR #7 | `GuardControllerTests.testPairThenScan`; manual tests `Guard-iOS/MANUAL-TESTS.md` B1 to B4 | Done, real iPhone test planned |
| The Mac is the central station: supervision, alerts, event log, encrypted backup | `Core/Sources/QRRoundsCore/`: `StationController.swift`, `Round.swift`, `StationAlert.swift`, `StationLog.swift`, `StationBackup.swift`, `BackupFile.swift`. The app is in `Station-macOS/QRRoundsStation/QRRoundsStation/`. J2, Station app (phase 3); PR #6 | `StationControllerTests.testRoundCompletesWhenEveryCheckpointIsVisited`, `StationControllerTests.testRefusedScanIsLoggedAndAlerted`, `StationControllerTests.testRestartFromTheBackup` | Done |
| Encrypted and authenticated channel over the local Wi-Fi | `Core/Sources/QRRoundsCore/`: `Handshake.swift`, `SecureChannel.swift`, `StationLink.swift`, `PhoneLink.swift`. Bonjour and TCP: `Station-macOS/QRRoundsStation/QRRoundsStation/StationServer.swift`, `Guard-iOS/QRRoundsGuard/QRRoundsGuard/GuardEngine.swift`. J2, Secure link (phase 2); PR #5 | `SecureLinkTests.testPairingScansAndReconnection`, `SecureChannelTests.testModifiedMessageIsRefused`. The Simulator run used one Mac, not Wi-Fi between two devices | Done, real iPhone test planned |
| The local network is not trusted | Core checks every byte from the network before using it. The phone keeps the station's key from the pairing code and refuses any other. J1, STRIDE (Spoofing, Tampering); J2, Secure link (phase 2) | `SecureLinkTests.testFakeStationIsRefused`, `SecureLinkTests.testSwappedEphemeralKeysAreRefused`, `SecureLinkTests.testModifiedFrameIsRefused` | Done |
| Devices pair with a QR code | `Core/Sources/QRRoundsCore/PairingCode.swift`, `PairingOffers.swift`. The station shows the code (`Station-macOS/QRRoundsStation/QRRoundsStation/Views/PairingView.swift`); the phone scans it (`Guard-iOS/QRRoundsGuard/QRRoundsGuard/QRScannerView.swift`). PR #5, PR #7 | `PairingCodeTests.testCodeRoundTrip`, `SecureLinkTests.testWrongPairingSecretIsRefused`; manual test `Guard-iOS/MANUAL-TESTS.md` B1 (with the camera) | Done, real iPhone test planned |
| Every message is signed and timestamped | Station messages carry the station's signature and time (`SecureChannel.swift`). A scan is a signed report that holds its time and the station's challenge (`ScanReport.swift`). The Hellos carry their time, and the guard's identity signs the whole handshake (`Handshake.swift`). J2, Messages | `SecureChannelTests.testStationMessageTimeWindow`, `SecureChannelTests.testSignatureCoversTheNumberAndTheConnection`, `ScanVerifierTests.testScanDatedInTheFutureIsRejected`, `HandshakeTests.testHelloTimeWindow` | Done |

## 2. Secure Enclave (slide 16)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| Keys are generated in the chip and never exported | `Guard-iOS/QRRoundsGuard/QRRoundsGuard/GuardKeys.swift`: `SecureEnclave.P256.Signing.PrivateKey`. The Keychain only keeps its `dataRepresentation`, which only this iPhone's Secure Enclave can use. Without a Secure Enclave, or in a Release build in the Simulator, the app refuses to run. The Simulator's Debug build uses a software key and says "Simulator: not secure". The station's keys are software keys in the Mac's Keychain (see section 6). PR #7 | No XCTest can reach the Secure Enclave: Core accepts any `ScanSigner`, and the tests use software keys. Manual tests `Guard-iOS/MANUAL-TESTS.md` B2 and B7 | Done, real iPhone test planned |
| Face ID authorizes each sensitive operation | The key's access control is `.privateKeyUsage` + `.biometryCurrentSet`, with a new `LAContext` for each signature (`GuardKeys.swift`). Every handshake and every scan asks for Face ID. A cancelled Face ID sends nothing (`Core/Sources/QRRoundsCore/GuardController.swift`) | `GuardControllerTests.testCancelledFaceIDSendsNothing`, `SecureLinkTests.testCancelledFaceIDSendsNothing`, `GuardControllerTests.testSlowFaceIDIsNotARefusal`; manual test `Guard-iOS/MANUAL-TESTS.md` B2 | Done, real iPhone test planned |
| Use the CryptoKit toolbox: AES-GCM, SHA-256, HMAC, P-256 ECDSA, P-256 ECDH + HKDF | All in `Core/Sources/QRRoundsCore/`. AES-GCM: `SecureChannel.swift`, `BackupFile.swift`. SHA-256: `KeyFingerprint.swift` and the handshake transcript. HMAC-SHA256: the pairing proof, `PairingCode.swift`. ECDSA P-256: `CheckpointCode.swift`, `ScanReport.swift`, station messages. ECDH P-256 + HKDF-SHA256: `Handshake.swift`. J2, Crypto choices | `HandshakeTests.testConstructionsAreTheDocumentedOnes`, `CheckpointCodeTests.testModifiedCodeIsRejected`, `PairingCodeTests.testProofWorksOnce`, `StationBackupTests.testEveryChangedByteIsRefused` | Done |
| Never invent your own cryptography | CryptoKit primitives only, in known constructions named in J2, Crypto choices: signed ephemeral ECDH (the TLS 1.3 and SIGMA pattern), HKDF, AES-GCM with a counter nonce (NIST SP 800-38D, 8.2.1). A distinct label for every signature, MAC and key derivation | `HandshakeTests.testConstructionsAreTheDocumentedOnes`, `HandshakeTests.testEveryLabelIsDifferent`, `SecureChannelTests.testNonceIsTheMessageNumber` | Done |

## 3. Key exchange (slide 17)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| ECDH P-256, only public keys are exchanged, HKDF derives the AES-GCM session key | `Core/Sources/QRRoundsCore/Handshake.swift`: HKDF-SHA256 with the transcript hash as salt, one AES-256 key per direction. J2, Secure link (phase 2); PR #5 | `HandshakeTests.testBothSidesDeriveTheSameSecrets`, `HandshakeTests.testTranscriptChangesTheKeys` | Done |
| New (ephemeral) keys every session, so a stolen key can't decrypt the past | `Handshake.swift`: both sides make a new ECDH key pair for each connection; the long-term keys only sign | `SecureLinkTests.testEveryConnectionHasNewSessionKeys`, `GuardControllerTests.testReconnectsWithANewHandshake` | Done |
| A fingerprint is compared via QR code, otherwise a man-in-the-middle is possible | The pairing QR code carries the station's public key and a one-time secret (`PairingCode.swift`). The phone keeps that key and refuses any other station. Both screens show a 6-digit comparison code. Fingerprints: `KeyFingerprint.swift` | `SecureLinkTests.testFakeStationIsRefused`, `GuardControllerTests.testFakeStationDuringPairingIsRefused`, `PairingCodeTests.testProofIsTiedToTheConnectionAndTheKey`, `SecureLinkTests.testComparisonCodesMatchAndChangeEveryAttempt` | Done |
| Anti-replay: nonce, timestamp, counter | Scans: `ReplayGuard.swift` (time within 120 s, nonce, counter per phone), checked by `ScanVerifier.swift`. The phone saves its counter before a scan leaves. Channel: the AES-GCM nonce is the message number | `ScanVerifierTests.testSameScanTwiceIsRejected`, `ScanVerifierTests.testCounterNotIncreasingIsRejected`, `ScanVerifierTests.testTenMinuteOldScanIsRejected`, `SecureChannelTests.testReplayedMessageIsRefused`, `StationLinkEventTests.testCountersSurviveARestart` | Done |

## 4. Challenge-response (slide 18)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| The Mac sends a one-time random challenge | `Core/Sources/QRRoundsCore/ScanChallenges.swift`: 16 random bytes, one use, 5 minutes, tied to one phone. Sent in a signed station message. PR #2, PR #5 | `ScanChallengesTests.testChallengesAre16RandomBytes`, `ScanChallengesTests.testChallengeWorksOnlyOnce`, `ScanChallengesTests.testChallengeExpiresAfterFiveMinutes` | Done |
| The iPhone signs it with its Secure Enclave key after Face ID | `ScanReport.swift` puts the challenge inside the signed report; `GuardKeys.swift` signs it in the Secure Enclave after Face ID | `ScanReportTests.testDraftIsBuiltAndSigned`, `ScanVerifierTests.testChallengeChangedAfterSigningIsRejected`; manual test `Guard-iOS/MANUAL-TESTS.md` B2 | Done, real iPhone test planned |
| The Mac verifies it with the public key registered at pairing | `ScanVerifier.swift`, check 1 (size and guard signature) and check 3 (replay and challenge), with the key kept in `PairedGuards.swift`. J2, Station checks, in order | `ScanVerifierTests.testScanSignedByAnotherPhoneIsRejected`, `SecureLinkTests.testGuardSignatureOverAnOldChallengeIsRefused`, `SecureLinkTests.testPhoneClaimingAnotherGuardsKeyIsRefused` | Done |

## 5. Defense in depth and Zero Trust (slide 15)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| Always verify every message, even on a home network | Every input is checked, cheap checks first: `Frame.swift` (size), `Handshake.swift`, `SecureChannel.swift`, `ScanVerifier.swift` (6 checks in order). The phone checks a checkpoint code before GPS and Face ID. J2, Checks, in order | `ScanVerifierTests.testChecksRunInOrder`, `SecureLinkTests.testBadHellosAreRefusedBeforeAnyWork`, `SecureChannelTests.testStationMessageBodiesAreChecked`, `GuardControllerTests.testFakeCodesAreRefusedBeforeGPSAndFaceID` | Done |
| Zero Trust: the station checks again what the phone already checked | Even from a paired phone, the station checks the checkpoint code, its serial and the zone again (`ScanVerifier.swift`). A revoked phone is cut off at once | `ScanVerifierTests.testHackedPhoneWithFakeCheckpointIsRejected`, `ScanVerifierZoneTests.testPhotoScannedFarAwayIsRejected`, `SecureLinkTests.testRevokedPhoneIsDisconnectedAndRefused` | Done |
| Zero Trust: the phone's own system is not trusted | No jailbreak detection and no App Attest, by design. A jailbroken phone can fake its GPS. J1, residual risks | None | Not done |
| Least privilege: only the iOS permissions really needed, when they are needed | Guard: the camera at the first scan, the location after the consent screen, "While Using the App" only, one reading per scan, no background mode (`Guard-iOS/Info.plist`, `LocationReader.swift`, `GuardModel.swift`). No microphone, contacts or photos. Station: sandboxed, incoming connections only (`Station-macOS/QRRoundsStation/QRRoundsStation.xcodeproj/project.pbxproj`). J2, Permissions and data (least privilege) | Manual tests `Guard-iOS/MANUAL-TESTS.md` B1 and B3 | Done, real iPhone test planned |
| Fail secure: on error or doubt, lock instead of opening | Refuse, show the reason, close the connection. The station never overwrites a backup it can't read, and doesn't answer a scan it couldn't save. The phone sends nothing if its counter wasn't saved, and gives up a scan with no answer after 10 s | `StationBackupTests.testUnreadableFileIsNeverOverwritten`, `StationControllerTests.testAnswersAreWithheldWhenTheScanCantBeSaved`, `GuardControllerTests.testUnsavedCounterSendsNothing`, `GuardControllerTests.testScanWithoutAnAnswerIsGivenUp`, `SecureLinkTests.testClosedLinkStaysClosed`; manual test `Station-macOS/MANUAL-TESTS.md` A5 | Done |

## 6. Data protection (slide 19)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| Files with "Complete" protection | The guard app writes no files: it keeps everything in the Keychain (`KeychainGuardStore.swift`). The station writes one file, its backup, with `.atomic` only: no file protection class is set (`Core/Sources/QRRoundsCore/BackupFile.swift`). The app encrypts that file itself: AES-256-GCM with a random nonce, the header as associated data, the key in the Keychain | `StationBackupTests.testWrongKeyIsRefused`, `StationBackupTests.testEveryChangedByteIsRefused`; manual test `Station-macOS/MANUAL-TESTS.md` A5 | Partly |
| Keychain "ThisDeviceOnly" with access conditioned on Face ID | Guard key: `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` with `.biometryCurrentSet` (`GuardKeys.swift`). The guard's other items (station public key, guard name, counter, consent) use the same class, not synchronizable, without Face ID (`KeychainGuardStore.swift`). Station keys: same class, data protection keychain, no Face ID or Touch ID: the station must keep signing and saving while the supervisor is away from the keyboard (`Station-macOS/QRRoundsStation/QRRoundsStation/KeychainStore.swift`) | Manual tests `Guard-iOS/MANUAL-TESTS.md` B5 (step 3) and B7, `Station-macOS/MANUAL-TESTS.md` A1 | Done, real iPhone test planned |
| Clipboard local to the device, with automatic expiry | Guard app: nothing can be copied (no text selection; only the name field the guard types), and the app never writes to the clipboard. Station: alert and log texts, fingerprints and the start-up problem can be selected and copied, with the normal macOS clipboard and no expiry. In Debug builds only, the text of each QR code too (`Station-macOS/QRRoundsStation/QRRoundsStation/Views/`) | Manual tests `Guard-iOS/MANUAL-TESTS.md` B5 (step 2), `Station-macOS/MANUAL-TESTS.md` A8 | Partly |
| Screen hidden in the app switcher | `Guard-iOS/QRRoundsGuard/QRRoundsGuard/Views/RootView.swift`: a `PrivacyCover` whenever the app is not active | Manual test `Guard-iOS/MANUAL-TESTS.md` B5 (step 1) | Done, real iPhone test planned |
| No secret or personal data in logs | No `print()` anywhere, and Core does no logging. The apps use `os.Logger` with every value marked `privacy: .private`. Station notifications have generic text only (`Notifier.swift`, `StationAlert.notificationBody`) | `StationControllerTests.testRefusedScanIsLoggedAndAlerted` (no names in a notification); manual tests `Station-macOS/MANUAL-TESTS.md` A7, `Guard-iOS/MANUAL-TESTS.md` B5 (step 4) | Done, real iPhone test planned |

## 7. GDPR (slide 6)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| Consent of the people concerned | A consent screen before the first GPS reading; the guard can say "Pas maintenant" (`Guard-iOS/QRRoundsGuard/QRRoundsGuard/Views/ConsentView.swift`). Its text and the legal basis are in `docs/privacy-gdpr.md`, sections 3 and 7. PR #3 | Manual test `Guard-iOS/MANUAL-TESTS.md` B3 (step 1) | Done, real iPhone test planned |
| Minimized data: location | One reading per scan, "While Using the App" only, no background mode (`LocationReader.swift`, `Guard-iOS/Info.plist`). Data inventory: `docs/privacy-gdpr.md`, section 2 | `GuardControllerTests.testZonedCheckpointNeedsAPosition`, `ScanReportTests.testGeoFixPlausibility`; manual test `Guard-iOS/MANUAL-TESTS.md` B3 | Done, real iPhone test planned |
| Minimized data: camera | The camera only reads QR codes; no image is saved (`QRScannerView.swift`). Asked at the first scan only | Manual tests `Guard-iOS/MANUAL-TESTS.md` B1 and B3 (step 5) | Done, real iPhone test planned |
| Minimized data: microphone | Not used: `Guard-iOS/Info.plist` has no microphone key | None needed | Done |
| Minimized data: kept only as long as needed, and the guards' rights | The station deletes old log entries after the retention period (`StationController.swift`). A guard's data can be shown, corrected and erased. `docs/privacy-gdpr.md`, sections 5 and 9 | `StationControllerTests.testRetentionDeletesOldEntries`, `StationControllerTests.testGuardsCanGetCorrectAndEraseTheirData`, `StationControllerTests.testErasingAGuardKeepsTheVisitWithoutTheGuard`; manual test `Station-macOS/MANUAL-TESTS.md` B4 | Done |

## 8. AI rules (slides 8 to 10)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| Keep a prompt log | `PROMPT_LOG.md`: one entry per AI task, with the prompt, who, what was checked and who reviewed it. The phase prompts are in `docs/prompts/2026-12-07-build-plan.md` | None (not code) | Done |
| Review and understand every line | The "Reviewed by" line of each `PROMPT_LOG.md` entry; the checklist in `.github/pull_request_template.md` | None (not code) | Done |
| A human validates every merge | Pull requests #1 to #9 on GitHub | None (not code) | Done |
| All security code is tested | 257 XCTests in `Core/Tests/QRRoundsCoreTests/`, run on macOS and on Linux. Each phase's entry in `PROMPT_LOG.md` reports a mutation check (each new check removed once, to see a test fail): phase 1, 41 of 41 caught; phase 2, 84 of 85; phase 3, 102 of 105; phase 4, 32 of 33. App code that Core can't reach has manual tests | `cd Core && swift test`; the manual tests | Done, real iPhone test planned |
| Forbidden: pasting secrets or real data | Tests and examples use made-up names and coordinates. Keys are made at first start; none is in the repo. PR checklist: "No secrets in the code, the commits or the AI prompts" | None (not code) | Done |
| Forbidden: merging unreviewed crypto code | Crypto code is only in `Core/Sources/QRRoundsCore/`. It came in through the phase pull requests, each logged with its reviewers in `PROMPT_LOG.md` | None (not code) | Done |
| Forbidden: an unverified dependency | No dependency: `Core/Package.swift` lists none, and the apps use Apple frameworks only. swift-crypto only ran Core's tests on Linux, in a Docker harness outside the repo (see the phase 1 entry of `PROMPT_LOG.md`) | None (not code) | Done |
| Forbidden: handing in work we can't explain | Each construction is named and explained in J2, Crypto choices, and each check in J2, Checks, in order. The code comments say why | `HandshakeTests.testConstructionsAreTheDocumentedOnes` (the code matches the doc) | Done |
| Pitfall: hard-coded secrets | Every key, secret, serial and challenge is random and made at run time (`SecureRandom.swift`, CryptoKit) | `PairingCodeTests.testSecretsAreRandom`, `CheckpointTests.testNewSerialsAreRandomAndWellFormed`, `ScanChallengesTests.testChallengesAre16RandomBytes` | Done |
| Pitfall: obsolete crypto (MD5, ECB, fixed IV, non-cryptographic randomness) | Only AES-256-GCM, P-256, SHA-256, HMAC-SHA256 and HKDF. GCM nonces are a counter (channel) or random (backup). Randomness comes from CryptoKit only (`SecureRandom.swift`) | `SecureChannelTests.testNonceIsTheMessageNumber`, `StationBackupTests.testSealAndOpen` | Done |
| Pitfall: made-up dependencies | No dependency (`Core/Package.swift`). APIs were checked in Apple's documentation or SDK headers, and both apps build in Xcode | The macOS build and test run | Done |
| Pitfall: unvalidated input | Everything from the network or a QR code is checked: size first, then format, version and ranges, then signatures (`Frame.swift`, `CheckpointCode.swift`, `PairingCode.swift`, `ScanReport.swift`, `Handshake.swift`) | `FrameTests.testOversizedFrameIsRefusedFromItsHeader`, `ScanVerifierTests.testRandomFieldsOfTheWrongSizeAreRejected`, `CheckpointCodeTests.testOtherQRCodesAreRejected`, `GuardControllerTests.testPairingInputIsChecked` | Done |
| Pitfall: chatty logs | See "No secret or personal data in logs" in section 6 | Manual tests `Station-macOS/MANUAL-TESTS.md` A7, `Guard-iOS/MANUAL-TESTS.md` B5 (step 4) | Done, real iPhone test planned |
| Pitfall: false confidence ("it compiles" is not "it's secure") | Attack tests for the threats in J1, and a mutation check in each phase. This file marks what only a real iPhone can show | See "All security code is tested" | Done, real iPhone test planned |
| Loop: specify, generate, human review, test, attack | Specify: the build plan and J1 (threats). Generate: logged in `PROMPT_LOG.md`. Review: the pull requests and "Reviewed by". Test: Core's tests and the manual tests. Attack: the attack tests and the mutation checks of each phase | None (not code) | Done |

## 9. Free Apple account (slide 4)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| No push notifications | Station alerts are local notifications on the Mac (`Station-macOS/QRRoundsStation/QRRoundsStation/Notifier.swift`). The phone gets its answers over the local link. Neither app has a push entitlement | None needed | Done |
| No iCloud | Keychain items are "this device only" and not synchronizable. No CloudKit or iCloud Drive; the station's backup is a local file | None needed | Done |
| No NFC | Checkpoints are QR codes read with the camera (`QRScannerView.swift`) | None needed | Done |
| Installed apps expire after 7 days | `Guard-iOS/SETUP.md`, section 8 and the troubleshooting table: reinstall from Xcode. `docs/demo-runbook.md`: reinstall within 7 days before the demo | Manual test `Guard-iOS/MANUAL-TESTS.md` B1 | Done, real iPhone test planned |

## 10. Graded deliverables (slide 20)

| Requirement | Where it's met | Test that proves it | Status |
|---|---|---|---|
| Git repo with review history | The GitHub repository: pull requests #1 to #9 | None (not code) | Done |
| Security dossier (STRIDE + crypto choices) | `docs/J1-scope-and-stride.md` (scope, STRIDE, residual risks), `docs/J2-architecture.md` (diagrams, crypto choices), this file. Personal data: `docs/privacy-gdpr.md` (#3) | None (not code) | Done |
| Commented prompt log | `PROMPT_LOG.md` | None (not code) | Done |
| Cross-audit report and fixes | `docs/audit/` (#4): plan, checklist and report template. The audit is planned | None (not code) | Not done |
| Live demo | `docs/demo-runbook.md` | The Simulator run on 2026-12-09: pairing, an accepted scan, a completed round | Done, real iPhone test planned |
