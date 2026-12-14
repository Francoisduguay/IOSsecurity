# J2: architecture and crypto choices

Where each part of QR Rounds lives, the crypto it uses and why, and how the layers cover for each other.
The threats are in [J1](J1-scope-and-stride.md); [requirements.md](requirements.md) maps each requirement
of the brief to the code and the tests.

**State on 2026-12-14.** Core has 257 unit tests, passing on macOS and on Linux. Both apps build in Xcode
(`IOSsecurity.xcworkspace`). With the guard app in the iPhone Simulator, pairing, an accepted scan and a
completed round worked. The Simulator has no Secure Enclave, Face ID or camera: those parts, and GPS zones,
are tested on a real iPhone with [`Guard-iOS/MANUAL-TESTS.md`](../Guard-iOS/MANUAL-TESTS.md), part B.

## Diagrams

### Architecture

The components, and where they live. Everything in Core is unit-tested; the apps draw screens and move
bytes.

```mermaid
flowchart LR
    subgraph Phone["Guard's iPhone app (phase 4)"]
        GScreens["SwiftUI screens"] --> GModel["GuardModel"]
        GModel --> Engine["GuardEngine: one serial queue, NWConnection, Bonjour"]
        Engine --> GController["GuardController (Core): pairing, reconnecting, one scan at a time"]
        GController --> PhoneLink["PhoneLink (Core): handshake, channel"]
        GController --> GKeys["GuardKeys: Secure Enclave key, Face ID"]
        GController --> GStore["KeychainGuardStore: pairing, counter, this device only"]
        GModel --> Location["LocationReader: one position per scan"]
        GModel --> Scanner["QRScannerView: camera"]
    end
    subgraph Mac["Station Mac app (phase 3)"]
        Screens["SwiftUI screens"] --> Model["StationModel"]
        Model --> Controller["StationController (Core)"]
        Controller --> Link["StationLink (Core): handshake, channel, pairing"]
        Link --> Verifier["ScanVerifier (Core): the six checks"]
        Controller --> Log["StationLog, Round, alerts (Core)"]
        Model --> Server["StationServer: NWListener, Bonjour, peer-to-peer"]
        Model --> Keys["StationKeys: Keychain, this device only"]
        Model --> Store["BackupStore (Core): AES-256-GCM file"]
        Model --> Notifier["Notifier: notifications, generic text"]
    end
    Engine <-->|"TCP on the local network, encrypted frames"| Server
```

### Pairing (once per phone)

The phone learns the station's key from the station's screen and pins it. The supervisor approves the
phone in front of them before its key is registered. The handshake in the middle is the one of every
connection, shown next.

```mermaid
sequenceDiagram
    actor Sup as Supervisor
    participant S as Station (Mac)
    participant P as Guard's iPhone
    actor G as Guard
    Sup->>S: Pair a phone
    S-->>G: Pairing QR code on screen: station key, Bonjour name,<br/>16-byte one-time secret, expiry (5 minutes)
    G->>P: Scans the pairing code, types their name
    Note over P: Checks the code's format and expiry,<br/>then pins the station key
    P->>S: Connection handshake (next diagram):<br/>the station signs with its key, the guard's key signs after Face ID
    P->>S: Encrypted identity: name, guard key, guard signature,<br/>proof = HMAC-SHA256 of the secret over label, transcript, guard key
    Note over S: The attempt uses up the code (one try, whatever the result).<br/>Checks: proof, expiry, phone not paired yet, guard signature
    Note over P,S: Both screens show the same 6-digit comparison code (HKDF from the session)
    Sup->>S: Compares the codes and the name, then Approve (within 2 minutes)
    Note over S: Registers the guard key and saves the backup
    S->>P: Encrypted and signed: pairing approved
    Note over P: Saves the pairing (station key, counter 0) in the Keychain
    S->>P: Encrypted and signed: first scan challenge
```

### Connection handshake (every connection)

A signed ephemeral Diffie-Hellman, as in TLS 1.3 and SIGMA (details in [Secure link](#secure-link-phase-2)).
New keys for every connection; any error closes it, and the phone starts again with a new handshake.

```mermaid
sequenceDiagram
    participant P as Guard's iPhone
    participant S as Station (Mac)
    P->>S: Hello, in clear: version, ephemeral key, 16 random bytes, time
    Note over S: Cheap checks first: frame size, version, type,<br/>time within 120 s, key. Only then its own key and signature
    S->>P: StationHello, in clear: ephemeral key, 16-byte challenge, time,<br/>signature over the transcript hash with the station's long-term key
    Note over P: Checks the signature with the pinned station key.<br/>Wrong key (a fake Mac): closes. No Face ID prompt.
    Note over P: Session keys: ECDH, then HKDF with the transcript as salt.<br/>Drops its ephemeral key (forward secrecy)
    Note over P: Face ID: the Secure Enclave signs the transcript,<br/>which holds the station's fresh challenge
    P->>S: Encrypted with AES-256-GCM: name, guard key, guard signature
    Note over S: The key must be a paired phone, then the guard's<br/>signature over this transcript. Anything wrong: closes
    S->>P: Encrypted and signed: scan challenge (16 bytes)
```

### One scan

The phone checks what it can before asking anything of the guard. The station checks everything again,
because it trusts nothing the phone says until the guard's signature is checked.

```mermaid
sequenceDiagram
    actor G as Guard
    participant P as Guard's iPhone
    participant SE as Secure Enclave
    participant S as Station (Mac)
    G->>P: Scans a checkpoint QR code
    Note over P: 1. Is the code signed by the pinned station key?<br/>No: refused here. No GPS, no Face ID, nothing sent
    Note over P: 2. One GPS reading, if the guard consented.<br/>Checkpoint with a zone and no position: nothing sent
    Note over P: 3. Report: code, challenge, position, counter + 1, time
    P->>SE: Sign the QRR1-SCAN label and the report
    SE->>G: Face ID
    SE-->>P: Signature. Cancelled or failed: nothing sent, counter unchanged
    Note over P: 4. Saves the counter in the Keychain. Fails: nothing sent
    P->>S: Encrypted: the signed scan
    Note over S: Message number, decryption, type, sizes, then the six checks:<br/>signature, format, replay and challenge,<br/>station's code, registry and serial, zone
    Note over S: Accepted: saved in the encrypted backup before the answer
    S->>P: Encrypted and signed: accepted or refused (the reason), next challenge
    Note over P: No answer within 10 s: the guard is told the scan<br/>may not count, and the phone connects again
```

## Crypto choices

Every primitive comes from CryptoKit; randomness only from CryptoKit's secure generator. The tests named
here are in `Core/Tests/QRRoundsCoreTests`; app files are in `Guard-iOS/QRRoundsGuard/QRRoundsGuard/`
and `Station-macOS/QRRoundsStation/QRRoundsStation/`.

| Choice | Protects against | Why this choice | Where in the code | Test that proves it |
|---|---|---|---|---|
| Checkpoint QR codes signed by the station (ECDSA P-256, `QRR1-CHECKPOINT` label) | Fake QR codes (spoofing) | Built into CryptoKit, no extra dependency; the phone only needs the station's public key, pinned at pairing. The label stops the signature being reused for something else | Core `CheckpointCode.swift`; checked by the phone in `GuardController.scan` and by the station in `ScanVerifier` (check 4); printed by the station app's `CheckpointsPDF.swift` | `CheckpointCodeTests` (`testModifiedCodeIsRejected`, `testCodeFromAnotherStationIsRejected`, `testSignatureWithoutDomainLabelIsRejected`); `GuardControllerTests.testFakeCodesAreRefusedBeforeGPSAndFaceID`; `ScanVerifierTests.testHackedPhoneWithFakeCheckpointIsRejected` |
| Pairing QR code (`QRR1P.`: station public key, Bonjour name, 16-byte one-time secret, 5-minute expiry), HMAC-SHA256 proof of the secret, 6-digit comparison code on both screens, supervisor approval | A phone pairing without being in front of the station; a photographed pairing code; a fake Mac at the first pairing; a phone nobody approved (spoofing) | The phone learns the station's key from the screen it points at and pins it: the screen is the starting point of trust, so the code needs no signature. The secret proves the phone scanned that screen: HMAC-SHA256 (RFC 2104) keyed with the secret, over a label, the handshake transcript and the guard's key, so a proof only works for one connection and one key; checked in constant time by CryptoKit. One attempt per code, whatever the result, then a new code. The comparison code comes from the session keys (HKDF), so the supervisor can check that the request on screen is the phone in front of them. The guard's key is registered only when the supervisor presses Approve (within 2 minutes) | Core `PairingCode.swift`, `PairingOffers.swift`, `PairedGuards.swift`, `StationLink.swift`, `PhoneLink.swift` | `PairingCodeTests` (`testProofWorksOnce`, `testFailedAttemptUsesTheCodeUp`, `testProofIsTiedToTheConnectionAndTheKey`); `SecureLinkTests` (`testWrongPairingSecretIsRefused`, `testReusedPairingSecretIsRefused`, `testExpiredPairingSecretIsRefused`, `testComparisonCodesMatchAndChangeEveryAttempt`, `testRejectedPairing`); `GuardControllerTests.testFakeStationDuringPairingIsRefused` |
| Handshake for every connection: signed ephemeral ECDH P-256 over the transcript, the pattern of the TLS 1.3 handshake and of SIGMA; key schedule HKDF-SHA256 | A fake Mac; a man-in-the-middle swapping keys; an unknown phone; a phone replaying an old handshake signature (spoofing); recorded traffic decrypted later if a long-term key leaks | Known construction, no new crypto. The station signs the hash of the whole conversation so far (transcript: both ephemeral keys, both random values, both times, its own long-term key) with its long-term key; the phone checks it with the pinned key. The guard signs the same transcript, which holds the station's fresh 16-byte challenge: challenge-response (slide 18). Session keys: HKDF-SHA256 (RFC 5869), salt = transcript hash, one AES-256 key per direction, distinct labels. Ephemeral private keys are never stored, so each connection has new keys and a later key leak doesn't decrypt old traffic (forward secrecy) | Core `Handshake.swift`, `PhoneLink.swift`, `StationLink.swift` | `SecureLinkTests` (`testFakeStationIsRefused`, `testSwappedEphemeralKeysAreRefused`, `testUnknownPhoneIsRefused`, `testPhoneClaimingAnotherGuardsKeyIsRefused`, `testGuardSignatureOverAnOldChallengeIsRefused`, `testEveryConnectionHasNewSessionKeys`); `HandshakeTests` (`testTranscriptCoversEveryByte`, `testConstructionsAreTheDocumentedOnes`) |
| Encrypted channel: AES-256-GCM, nonce = 64-bit message number padded with zeros, transcript hash as additional authenticated data; every station message signed and timestamped | Messages read, changed, replayed, reordered or dropped on the network, or moved to another connection (tampering, information disclosure) | AES-GCM with a deterministic nonce (NIST SP 800-38D, section 8.2.1): each direction has its own key and counts from 0, so a nonce is never used twice with a key. Only the next message number is accepted, checked before decrypting. Station messages are also signed with the station's key (label, transcript, number, type, time, body) and carry the time (±120 s); a phone's scan counts as signed by the guard's scan signature | Core `SecureChannel.swift` | `SecureChannelTests` (`testNonceIsTheMessageNumber`, `testReplayedMessageIsRefused`, `testMissingOrReorderedMessageIsRefused`, `testModifiedMessageIsRefused`, `testMessageFromAnotherConnectionIsRefused`, `testReflectedMessageIsRefused`, `testSignatureCoversTheNumberAndTheConnection`, `testStationMessageTimeWindow`) |
| Frames and limits: 4-byte big-endian length, 64 KiB at most, refused from the header; 16 connections; 10 s to finish a handshake; one scan at a time per phone | Denial of service (slide 14): huge frames, many idle connections, slow handshakes, a flood of scans | Cheap checks first: frame size from the header, then version, size and type, then time, and signatures last. Each scan must answer the challenge sent with the previous answer, so a phone has one scan in flight | Core `Frame.swift`, `StationLink.swift`, `PhoneLink.swift` | `FrameTests.testOversizedFrameIsRefusedFromItsHeader`; `SecureLinkTests` (`testBadHellosAreRefusedBeforeAnyWork`, `testHandshakeTimesOut`, `testConnectionLimit`, `testOneScanAtATime`) |
| Scan reports signed by the guard's phone (ECDSA P-256, `QRR1-SCAN` label) | Modified scans (tampering), "I never did that round" (repudiation) | Same algorithm as the QR codes. The station checks the exact bytes received and never re-encodes the JSON; the label stops a signature being reused for something else | Core `ScanReport.swift`, `ScanVerifier.swift` (check 1) | `ScanVerifierTests` (`testReportChangedAfterSigningIsRejected`, `testScanSignedByAnotherPhoneIsRejected`, `testSignatureWithoutScanLabelIsRejected`, `testOversizedReportIsRejected`) |
| Secure Enclave key (P-256) signing each handshake and each scan, unlocked by Face ID: access control "private key usage" + "biometry current set", "when unlocked, this device only" | Skipping Face ID (elevation of privilege); a copied or stolen key; "it wasn't me" (repudiation) | The private key is made in the chip and never leaves it: CryptoKit gives an encrypted blob (`dataRepresentation`), kept in the Keychain, that only this iPhone's Secure Enclave can use. The chip checks Face ID at each signature, not an `if` in the app; a new `LAContext` each time, so a Face ID is never reused. "Biometry current set": a face added later stops the key for good, and the guard pairs again. Same algorithm as before (ECDSA P-256), so the station doesn't change | Guard app `GuardKeys.swift`; the order around it in Core `GuardController.positionRead` | Core, with a software signer that can be "cancelled": `GuardControllerTests.testCancelledFaceIDSendsNothing`, `SecureLinkTests.testCancelledFaceIDSendsNothing`. The chip itself: on a real iPhone, `Guard-iOS/MANUAL-TESTS.md` B2 and B7 (manual) |
| Nonce + timestamp + counter | Replay of a recorded scan | Timestamp: a recording only works for ±120 s. Nonce: the same scan can't be accepted twice in that window. Counter: old scans are refused for good, and gaps show scans that never arrived. One memory per phone. The phone saves its counter before a scan leaves, so a restart never reuses a number | Core `ReplayGuard.swift`, `ScanVerifier.swift` (check 3); phone side `GuardController.positionRead` | `ScanVerifierTests` (`testSameScanTwiceIsRejected`, `testCounterNotIncreasingIsRejected`, `testTenMinuteOldScanIsRejected`, `testScanDatedInTheFutureIsRejected`); `ReplayGuardTests.testOldNoncesAreForgotten`; `GuardControllerTests` (`testRestartKeepsTheCounter`, `testUnsavedCounterSendsNothing`) |
| One-time challenge per scan (challenge-response, slide 18): the station sends each phone 16 random bytes, and the guard signs them inside the scan report | Replay of a recorded scan; a scan prepared in advance; a scan made while not connected to the station | The known challenge-response pattern of slide 18, using the guard's existing scan signature: no new crypto. One outstanding challenge per phone (a new one cancels the old one), valid 5 minutes, single use. It is used up as soon as a correctly signed scan presents it, even if a later check refuses the scan, but a scan with a bad signature can't use it up. A challenge is not a secret (useless without the guard's key), so a plain lookup is fine. Sent over the secure link: the first one when the phone connects, then one with every scan result | Core `ScanChallenges.swift`, `ScanVerifier.swift` (check 3), `StationLink.swift` | `ScanChallengesTests` (`testChallengeWorksOnlyOnce`, `testChallengeExpiresAfterFiveMinutes`, `testChallengeOfAnotherPhoneIsRefused`); `ScanVerifierTests` (`testChallengeCannotBeReused`, `testMadeUpChallengeIsRejected`, `testChallengeIsUsedUpEvenIfALaterCheckFails`, `testRefusalBeforeCheck3DoesNotUseUpTheChallenge`) |
| Checkpoint serial (8 random bytes, hex) and optional zone (center, radius 5 to 5000 m) inside the station-signed QR payload, and a station-side checkpoint registry | An old printed or photographed code after a regeneration; a deleted checkpoint; a photo of the code scanned somewhere else (spoofing) | Serial and zone are covered by the station's ECDSA signature, so nobody can edit them. The station only accepts checkpoints in its registry with their current serial. Zone check: haversine distance ≤ radius + min(GPS accuracy, 50 m), with 1 mm of slack for rounding; no GPS position at a checkpoint with a zone → refused (fail secure); accuracy worse than 100 m → accepted with a warning. Names and zones are validated when created and when read from a QR code | Core `Checkpoint.swift`, `CheckpointRegistry.swift`, `GeoDistance.swift`, `ScanVerifier.swift` (checks 5 and 6) | `ScanVerifierZoneTests` (`testPhotoScannedFarAwayIsRejected`, `testZoneEdge`, `testAccuracyCountsForAtMost50Meters`, `testNoGPSAtAZonedCheckpointIsRejected`, `testOldCodeAfterRegenerationIsRejected`, `testDeletedCheckpointIsRejected`); `CheckpointCodeTests` (`testEditedZoneIsRejected`, `testEditedSerialIsRejected`) |
| Stored evidence: the station keeps the exact signed bytes of every accepted scan and can check them again | "That scan never happened", "the station made it up" (repudiation) | No new crypto: the guard's ECDSA signature is checked again with the key registered at pairing, then the checkpoint code inside with the station's key. A guard's export holds both public keys, so anyone can check it without the station | Core `ScanEvidence.swift`, `StationLog.swift`, `StationController.swift` | `StationLogTests.testEvidenceChecksTheReportAndTheCheckpointCode`; `StationControllerTests` (`testAcceptedScanKeepsCheckableEvidence`, `testAcceptedScansAreSavedBeforeTheAnswer`) |
| Station backup: one file, AES-256-GCM with a random 96-bit nonce for every save, the header (`QRR1-BACKUP` label and version) as additional authenticated data; 256-bit key from CryptoKit, in the data protection keychain | The saved log, paired phones and checkpoints read or changed on the Mac (tampering, information disclosure); deleting it to erase the log (repudiation) | CryptoKit's AES-GCM, no new construction. Random nonces (NIST SP 800-38D, section 8.2.2) because the same key encrypts every save, across launches, and a counter would have to be stored safely; with random nonces one key may encrypt up to 2^32 files (section 8.3), and the station saves at most about once a second. The header in the additional data means a file of another kind or version can't pass for this one. Order when reading: size, label, version, tag, then the contents' own checks. A file that can't be read is never overwritten | Core `BackupFile.swift`, `StationBackup.swift`; station app `StationModel.swift` | `StationBackupTests` (`testEveryChangedByteIsRefused`, `testWrongKeyIsRefused`, `testCutOrEmptyFileIsRefused`, `testTooLargeIsRefusedFirst`, `testContentsAreCheckedAfterDecryption`, `testUnreadableFileIsNeverOverwritten`); on the Mac, `Station-macOS/MANUAL-TESTS.md` A5 (manual) |
| Station keys (P-256 signing key, AES-256 backup key) in the data protection keychain: `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, not synchronizable | Keys copied with the Mac's files or its backups, or synced to iCloud | "This device only" keeps them out of backups and off other Macs. New keys only on the very first launch (no keys and no backup file): otherwise the station stops and says why, rather than making keys silently, which would cut off every phone | Station app `KeychainStore.swift`, `StationModel.swift` | Manual, on the Mac: `Station-macOS/MANUAL-TESTS.md` A1 and A5 |
| Key fingerprint: SHA-256 of the public key (X9.63), first 16 bytes in hex, in groups of 4 | Comparing two keys by eye: the station's on the phone, a phone's on the station | The usual form (like SSH and Signal). 128 bits are far beyond a search for another key with the same fingerprint. The short form (the first 4 hex digits) only names the Bonjour service; it is not a security check: the handshake checks the whole key | Core `KeyFingerprint.swift` | `StationLogTests.testFingerprint`; `StationControllerTests.testServiceNameAndFingerprint` |
| A distinct label for every signature, MAC and key derivation | A signature or MAC made for one purpose accepted for another | Domain separation: `QRR1-CHECKPOINT`, `QRR1-SCAN`, `QRR1-HANDSHAKE-STATION`, `QRR1-HANDSHAKE-GUARD`, `QRR1-PAIRING-PROOF`, `QRR1-STATION-MESSAGE`, `QRR1-TRANSCRIPT`, and three HKDF labels. No signed or MACed label is the start of another | Core `CheckpointCode.swift`, `ScanReport.swift`, `Handshake.swift`, `PairingCode.swift`, `SecureChannel.swift`, `BackupFile.swift` | `HandshakeTests.testEveryLabelIsDifferent`; `CheckpointCodeTests.testSignatureWithoutDomainLabelIsRejected`; `ScanVerifierTests.testSignatureWithoutScanLabelIsRejected`; `SecureChannelTests.testStationMessageLabelIsItsOwn` |
| Random values (nonces, challenges, serials, pairing secrets) only from CryptoKit's secure generator | Predictable values (slide 9: non-cryptographic randomness) | One small helper, so there is one place to review | Core `SecureRandom.swift` | `ScanChallengesTests.testChallengesAre16RandomBytes`; `CheckpointTests.testNewSerialsAreRandomAndWellFormed`; `PairingCodeTests.testSecretsAreRandom` |

## Known constructions we followed (slide 16)

The golden rule of slide 16 is never to invent our own cryptography. Every piece of QR Rounds is a
CryptoKit primitive used in a published, well-known way:

- **Signed ephemeral Diffie-Hellman** for every connection: the pattern of the TLS 1.3 handshake
  (RFC 8446) and of SIGMA (Krawczyk, 2003). Each side signs the transcript hash; the keys come from an
  ephemeral ECDH. The one difference (no separate "Finished" MAC) is explained in
  [Secure link](#secure-link-phase-2).
- **HKDF** (RFC 5869) for the session keys and the comparison code, **HMAC** (RFC 2104) for the pairing
  proof, **ECDSA P-256** (FIPS 186) for every signature, **SHA-256** for the transcript and fingerprints.
- **AES-GCM** (NIST SP 800-38D): a counter nonce on the link (section 8.2.1), a random nonce for the backup
  file (section 8.2.2), and the rules on how many messages one key may encrypt (section 8.3).
- **Challenge-response** (slide 18): the station's fresh challenge is signed by the guard's key, at every
  connection and in every scan.
- **Key pinning with out-of-band verification**: the station's key comes from its screen (the pairing QR
  code), never from the network; a short code shown on both screens ties the request to the phone in
  front of the supervisor (like Bluetooth's numeric comparison).
- **Secure Enclave key with access control**: Apple's documented way to keep a P-256 key in the chip and
  require biometrics for each use (`SecAccessControlCreateWithFlags`, CryptoKit `SecureEnclave.P256`).
- **Domain separation**: a distinct label in front of everything that is signed, MACed or derived.
- **Verify the exact bytes**: the station checks the signature over the bytes it received and never
  re-encodes them before checking.

## Defense in depth and Zero Trust (slide 15)

Each layer stops an attack on its own; when one falls, the next one still holds.

| Layer | What it stops | Where | If this layer falls |
|---|---|---|---|
| The checkpoint QR code | A fake or edited code: the phone checks the station's signature before GPS and Face ID, and the station checks it again | `CheckpointCode`, `GuardController.scan`, `ScanVerifier` check 4 | A patched phone that skips its own check still meets the station's check 4 |
| The position | A photo of a code scanned somewhere else: the zone check | `ScanVerifier` check 6, `GeoDistance` | Faked GPS (jailbroken phone): the challenge still forces the phone to be connected to the station at that moment, and the log keeps the signed position for later checks |
| The guard's key in the Secure Enclave, with Face ID | Someone else using the phone; a copied key; skipping Face ID in the app | `GuardKeys.swift` | Without Face ID, nothing is signed: the station refuses unsigned or wrongly signed scans (check 1) |
| The secure link | A fake Mac, a man-in-the-middle, someone reading or changing messages on the Wi-Fi | `Handshake`, `SecureChannel`, `PhoneLink`, `StationLink` | Each scan is also signed by the guard's key and holds a one-time challenge: a scan can't be changed or replayed even inside a broken channel |
| The station's checks on every scan | Anything the phone sends that is wrong: signature, format, replay, challenge, checkpoint, serial, zone | `ScanVerifier` (six checks, in order) | The evidence of every accepted scan is kept and can be checked again later by anyone |
| Storage | The saved log, phones and checkpoints read or changed on the Mac; secrets on the phone copied elsewhere | `BackupFile` (AES-GCM), Keychain "this device only" on both devices | An unreadable backup stops the station; it is never overwritten or silently replaced |
| Supervision | What gets through: the station logs every refusal with its reason and raises an alert | `StationLog`, `StationAlert`, `Notifier` | Log and notifications are rate-limited, so a flood can't hide the rest |

The three rules of slide 15, and where they show:

- **Always verify every message, even on a home network.** The Wi-Fi is never trusted: every connection
  runs the full handshake, every message is numbered and authenticated, every station message is signed,
  and every scan goes through the six checks, even from a paired phone on a connection that was fine a
  second ago.
- **Least privilege.** The phone asks for the camera at the first scan, for location only "While Using the
  App" and only after the consent screen, and has no background mode
  ([Permissions and data](#permissions-and-data-least-privilege)). The station asks only for local network
  access and notifications. A guard's key can sign scans and handshakes, nothing else; the phone holds no key that
  could sign a checkpoint code.
- **Fail secure.** On any error the connection closes and the phone starts again with a new handshake; a
  suspicious session is never repaired. A refused or cancelled Face ID sends nothing. A scan that can't
  be saved gets no "accepted". A backup that can't be read stops the station.

## Data protection (slide 19)

| Slide 19 item | Guard's iPhone | Station (Mac) |
|---|---|---|
| Files with "Complete" protection | The app writes no files at all: everything it keeps is in the Keychain (below) | One file, the backup. It is encrypted by the app itself (AES-256-GCM, key in the Keychain) and written atomically; it is not written with a file protection class |
| Keychain "ThisDeviceOnly", access conditioned on Face ID | The guard's key: Secure Enclave, "when unlocked, this device only", Face ID for every use ("biometry current set"). The pairing, the counter and the consent: "when unlocked, this device only", not synchronized; they hold no secret, so they need no Face ID | Both keys: "when unlocked, this device only", not synchronized. No biometric condition: the station must keep running and saving while the supervisor is away from the keyboard |
| Clipboard local to the device, with automatic expiry | Nothing can be copied: the app offers no copy, so nothing reaches the clipboard | The supervisor can select and copy some text: log lines and alerts (guard and checkpoint names, refusal reasons: at most a distance, never coordinates), key fingerprints and error messages. macOS has no expiry for its clipboard: see Known limits of the station app |
| Screen hidden in the app switcher | The app shows a cover as soon as it leaves the screen (`RootView.swift`) | Not done: the Command-Tab switcher shows only icons, but Mission Control shows the windows as they are. The station is meant to stay open on the supervisor's desk |
| No secret or personal data in logs | No `print`. `os.Logger` with every value marked private. Notifications: none | No `print`. `os.Logger` with every value marked private. Notifications use generic text; the details are only in the app. The round log names the guard and the checkpoint, never the position |

GDPR (slide 6): the data inventory, the consent screen's text, the retention period (60 days) and the
iOS permission texts are in [privacy-gdpr.md](privacy-gdpr.md).

## Station checks, in order

`ScanVerifier.verify` runs these checks on every scan. The first one that fails gives the reason written in the round log.

1. The size of the report (4 KB at most, a cheap check), then the guard's signature over the exact bytes received. Nothing is parsed before this.
2. Decode the report, then check the version (2), the size of the nonce and the challenge (16 bytes each) and that the GPS position can exist.
3. Replay checks (timestamp ±120 s, nonce, counter) and the one-time challenge. Both run, and both save their state before going on.
4. The checkpoint code inside the report is signed by this station.
5. The checkpoint is in the station's registry, with its current serial.
6. The zone, if the checkpoint has one.

Why this order:

- Nothing from the phone is parsed or trusted before the guard's signature is checked. The only thing checked before it is the size, which costs nothing (slide 15: verify every message).
- Then cheap format checks, then the state (replay, challenge), then the content (checkpoint, registry, zone). The first failure refuses the scan (fail secure).
- A scan refused at check 1 or 2 changes nothing. So someone without the guard's key can't use up the guard's challenge or counter.
- From check 3 on, a correctly signed scan uses up its nonce, counter number and challenge, even if a later check refuses it. So neither the same bytes nor the same challenge ever get a second try.

## Secure link (phase 2)

Pure code in Core, with no networking: `PhoneLink` (phone side) and `StationLink` (station side) take the
bytes received and return what to do (send, show, close). The apps only move bytes (phases 3 and 4).
Every connection runs the full handshake, with new keys. Any error closes the connection: a suspicious
session is never repaired, the phone connects again with a new handshake.

The construction is the signed ephemeral Diffie-Hellman of the TLS 1.3 handshake and of SIGMA (Krawczyk,
2003): each side signs the hash of the whole conversation (the transcript), and the session keys come from
an ephemeral ECDH, through HKDF with the transcript as salt. One difference: there is no separate
"Finished" MAC. The phone's first encrypted message (its identity) only opens with the right keys and the
right transcript (AES-GCM, transcript as additional data), which confirms the keys.

The messages are drawn in [Pairing](#pairing-once-per-phone) and
[Connection handshake](#connection-handshake-every-connection) at the top.

### Messages

| Message | Content |
|---|---|
| Frame (every message) | 4-byte big-endian length (1 to 65,536), then that many bytes |
| Hello, phone → station, in clear (91 bytes) | version (1), type (1), ephemeral P-256 key (65, X9.63), random (16), time in ms (8, big-endian) |
| StationHello, station → phone, in clear (155 bytes) | the same fields with type 2, the random bytes being the station's challenge; then the station's signature (64) over `"QRR1-HANDSHAKE-STATION\0" ‖ transcript` |
| Transcript hash | SHA-256 over `"QRR1-TRANSCRIPT\0"`, the station's long-term public key, the Hello, and the first 91 bytes of the StationHello |
| Session secrets | ECDH shared secret → HKDF-SHA256, salt = transcript: 32 bytes with `"QRR1 key phone to station"`, 32 bytes with `"QRR1 key station to phone"`, 8 bytes with `"QRR1 comparison code"` (read as a number, modulo 1,000,000, 6 digits) |
| Channel frame | message number (8, big-endian), AES-256-GCM ciphertext, tag (16). Nonce = 4 zero bytes ‖ message number. Additional data = transcript |
| Phone → station | type 1, identity (JSON): name (guard name rules), guard public key (65), signature (64) over `"QRR1-HANDSHAKE-GUARD\0" ‖ transcript`, pairing proof (32, first pairing only) = HMAC-SHA256(secret, `"QRR1-PAIRING-PROOF\0"` ‖ transcript ‖ guard key). Type 2, scan: a `SignedScan` (report up to 4 KB, signature 64) |
| Station → phone | type (1), time in ms (8), signature (64) over `"QRR1-STATION-MESSAGE\0"` ‖ transcript ‖ message number ‖ type ‖ time ‖ body, then the body: pairing approved (1, empty), pairing rejected (2, empty), scan challenge (3, 16 bytes), scan result (4, JSON: accepted, a sentence of 1,000 bytes at most, next challenge of 16 bytes) |

Each signature, MAC and key derivation has its own label, and no signed or MACed label is the start of
another (`HandshakeTests.testEveryLabelIsDifferent`). `HandshakeTests.testConstructionsAreTheDocumentedOnes`
rebuilds every row of this table from scratch and compares.

### Checks, in order

Cheap checks come before expensive ones (signatures), so a stranger can't make either side work hard.

- **Station, on a Hello:** frame size (from the 4-byte header), version, size and type, time (±120 s), then
  the ephemeral key. Only then does it make its own keys and sign.
- **Phone, on the StationHello:** frame size, version, size and type, time, key and signature format, then
  the station's signature with the key pinned at pairing. Only then does it derive the keys and ask for
  Face ID (so a fake Mac never gets a Face ID prompt).
- **Station, on the identity:** message number, decryption, type, every field's size and the name rules.
  Reconnection: the key must be a paired phone, then the guard's signature. First pairing: the attempt uses
  up the code on screen; the proof must match that code and the code must not have expired; the phone must
  not be paired already; then the guard's signature; then the supervisor decides.
- **Phone, on a station message:** message number, decryption, size and type, time, the station's
  signature, then the body, then whether this message is expected now (one scan in flight).
- **Station, on a scan:** message number, decryption, type and sizes, then the six checks of
  `ScanVerifier` (above). A refused scan doesn't close the connection: the answer brings the next challenge.

### Limits (denial of service)

| Limit | Value | Where |
|---|---|---|
| Frame size | 64 KiB, refused from the header | `Frame.swift` |
| Connections open at once | 16; more are refused at once | `StationLink.maxConnections` |
| Time to finish a handshake | 10 s, both sides (`tick()` closes it) | `Handshake.timeout` |
| Time for the supervisor to approve | 2 minutes | `StationLink.approvalTimeout` |
| Pairing code | 5 minutes, one attempt | `PairingCode.lifetime`, `PairingOffers` |
| Scans in flight per phone | 1 | `PhoneLink`, and each scan needs the last challenge |
| Clock difference accepted | ±120 s (hellos, station messages, scans) | `Handshake.maxClockSkew` |

### Known limits

- **Trust starts at the screen.** Someone who can change what the station's screen shows (or stick a fake
  pairing QR code on it) can make a phone pin their key. Out of scope: physical access to the station.
- **Anyone on the network can use up a pairing code** (one attempt with a wrong proof), so the supervisor
  has to show a new one. It can't pair anything, and the station shows "pairing code used". Anyone can also
  keep the 16 connection slots busy, 10 seconds at a time. No per-address limit was added: a phone on
  peer-to-peer Wi-Fi uses a link-local address, and an attacker can use many addresses (J1, Denial of service).
- **The comparison code alone** (6 digits) would not stop a man-in-the-middle that tries many keys. It
  doesn't have to: the station's signature over the transcript already stops any man-in-the-middle. The code
  ties the request on the station's screen to the phone in front of the supervisor.
- **A lost "approved" message:** the station has registered the phone, but the phone didn't get the answer.
  The phone app (phase 4) then shows "The station's answer was lost", with "Check with the station" (a
  normal connection, which works only if the station registered the phone) and "Pair again". Otherwise the
  supervisor revokes the phone and pairs it again.
- **Clocks** must be within 2 minutes of each other.
- **Memory:** Swift doesn't promise to wipe a key from memory when it is dropped. Ephemeral keys are not
  stored after the handshake, but their bytes may stay in memory until reused.

## Station app (phase 3)

> Built in Xcode on macOS (`Station-macOS/QRRoundsStation`), and run with the guard app in the iPhone
> Simulator: pairing, an accepted scan and a completed round. `Station-macOS/MANUAL-TESTS.md` lists the
> tests to run. Everything in this section that is in Core is unit-tested.

### Components

| Component | Where | Role |
|---|---|---|
| `StationController` | Core | The whole station without screens or network: the link, the round log, the current round, the alerts, the pairings waiting for approval, and the backup's contents. Every network event and every click goes through it; it returns the bytes to send and the connections to close |
| `StationLog`, `Round`, `StationAlert`, `ScanEvidence` | Core | The log (numbered entries, the reason of every refusal, the evidence of every accepted scan), rounds (checkpoints and a time limit), alerts, and checking the evidence again |
| `StationBackup`, `BackupFile`, `BackupStore` | Core | What is saved, how it is encrypted, and the file (never overwritten when unreadable) |
| `StationModel` | App | Starts the station (keys, then backup, then network) or shows why it can't; runs every controller call and does what it returns |
| `StationServer` | App, Network | `NWListener` advertising `_qrrounds._tcp` with peer-to-peer Wi-Fi, and one `NWConnection` per phone. Moves bytes only |
| `StationKeys`, `KeychainStore` | App, Security | The two keys in the data protection keychain |
| `Notifier` | App, UserNotifications | macOS notifications for alerts, with generic text |
| `QRCodeImage`, `CheckpointsPDF` | App, CoreImage, SwiftUI, Core Graphics | QR codes on screen and the PDF to print |

### What happens on each event, in order

1. **Bytes from a phone** (or a connection opened or closed): the server gives them to the controller,
   which runs the secure link's checks (frame, message number, decryption, type, then the six checks of
   `ScanVerifier` for a scan) and updates the log, the round and the alerts.
2. **If a scan was accepted**, the backup is saved **before** anything is sent: a scan the phone shows as
   accepted is already on disk, with its evidence. If that save fails, nothing is sent: the connections
   are closed instead (`NetworkCommand.withoutAnswers`), the phone reconnects and the guard scans again.
3. The commands run: send, or close (a closed connection first sends what is queued, and is cut after 2 s).
4. New alerts become notifications: at most one per kind of alert per minute, with generic text.
5. **Every second:** time limits (handshake 10 s, approval 2 min, the round), the count of refused
   connections, the retention once a day, then a save if anything changed.
6. **The supervisor's actions** (approve, reject, revoke, rename, checkpoints, rounds): the controller,
   then a save, then the commands. An approved phone is on disk before it is told it is paired.

### Startup (fail secure)

1. The keys: both are read. New ones are made only if there are no keys **and** no backup file (the very
   first launch). Only one key, or keys without a backup file, or a backup without keys: the station stops
   and says why.
2. The backup: size (256 MiB at most), label, version, decryption (AES-GCM tag), then the contents' own
   checks (log numbers rising and never reused, guard keys valid and unique, checkpoint IDs unique and
   below the next number). Any failure: the station stops, says why, and never overwrites the file.
3. The controller starts from the backup, logs "Station started", deletes the entries older than 60
   days, and the backup is saved.
4. The listener starts. Listening needs no permission; advertising the Bonjour service needs local
   network access (Apple TN3179): `NSLocalNetworkUsageDescription` and `NSBonjourServices`.

From the problem screen, the supervisor can choose "Start a new, empty station". The old file is kept
under another name. With missing keys, new keys are made, and every phone must pair again.

### Limits

| Limit | Value | Where |
|---|---|---|
| Refused connections written to the log | 5 a minute; the rest counted in one line | `StationController.refusalsLoggedPerMinute` |
| Notifications | 1 per kind of alert a minute (all alerts stay in the app) | `StationController.notificationInterval` |
| Alerts kept in the app | 100, newest first (all are in the log) | `StationController.maxAlerts` |
| Log retention | 60 days, applied at launch and every day (docs/privacy-gdpr.md) | `StationLog.retentionDays` |
| Backup file read | 256 MiB at most | `BackupFile.maxFileSize` |
| Round time limit | 1 minute to 24 hours | `Round.durationRange` |
| A typed number (zone) | Digits, one point or comma, a sign; 20 characters at most | `CheckpointZone.init(latitudeText:longitudeText:radiusText:)` |

### Known limits

- **Copied text has no expiry.** The supervisor can copy log lines, alerts and fingerprints (names,
  never coordinates); macOS keeps its clipboard until the next copy, and Universal Clipboard can pass it
  to the supervisor's other Apple devices. Slide 19 asks for a local clipboard that expires; that exists
  on iOS, and the guard app offers no copy at all.
- **Each save rewrites the whole file.** Fine for one site and 60 days of entries. A paired phone that
  sends a flood of accepted scans makes the station save once per scan; the supervisor can revoke it.
- **Up to one second of other events** (connections, refused scans) can be lost if the Mac crashes. Accepted
  scans and the supervisor's actions are saved before their answers.
- **Alerts are not saved**; the log, which has every one of them, is.
- **The station's own lines are not signed.** A scan's evidence is (by the guard's phone), but the times
  and refusals the station writes are only as trustworthy as the Mac.
- **Times are the Mac's clock.**

## Guard app (phase 4)

> Built in Xcode (`Guard-iOS/QRRoundsGuard`) and run in the iPhone Simulator with the station: pairing
> and an accepted scan. The Secure Enclave, Face ID, the camera and GPS zones need a real iPhone:
> `Guard-iOS/MANUAL-TESTS.md`, part B. Everything in this section that is in Core is unit-tested
> (`GuardControllerTests`).

### Components

| Component | Where | Role |
|---|---|---|
| `GuardController` | Core | The whole phone without screens, camera, GPS or network: pairing, connecting again after any error, and one scan at a time, in a fixed order of checks. Every network event and every tap goes through it; it returns what to do (connect, send, close, read the position) |
| `PhoneLink` | Core | The phone's side of the secure link (phase 2). `identitySent` tells the controller whether the station has checked this phone |
| `GuardStore`, `GuardPairing` | Core | Where the pairing and the counter are saved (a protocol: the app's Keychain, the tests' memory). What is read back is checked again: the station's key (65 bytes, on the curve), the names, the counter's size |
| `GuardEngine` | App, Network | Runs the controller, the `NWConnection` (Bonjour `_qrrounds._tcp`, peer-to-peer Wi-Fi) and a one-second tick on one serial queue. Face ID blocks this queue, never the screen. Callbacks of an older connection are ignored (connection numbers) |
| `GuardModel` | App, SwiftUI | Starts the app (keys, then saved state), asks for each permission when it is first needed, shows the consent screen, and copies the controller's state to the screens (numbered snapshots, so an older one never replaces a newer one) |
| `GuardKeys` | App, CryptoKit, Security, LocalAuthentication | The Secure Enclave key; the Simulator's software key (Debug only) |
| `KeychainGuardStore` | App, Security | The pairing, the counter and the consent, in the Keychain: "when unlocked, this device only", not synchronized |
| `LocationReader` | App, CoreLocation | One reading per scan (`requestLocation()`), "While Using the App" only, at most 30 s old, 10 s at most |
| `QRScannerView` | App, AVFoundation, UIKit | The camera; only the code's text is used |
| `Info.plist`, `PrivacyInfo.xcprivacy` | App | The permission texts (from docs/privacy-gdpr.md), the Bonjour service, the privacy manifest |

### A scan, in order

1. "Scan checkpoint" works only when connected, with the station's challenge, and with no other scan on
   its way.
2. The code is checked with the station key pinned at pairing (`CheckpointCode.verify`). A fake code, a
   code from another station or a damaged code is refused here: no GPS reading, no Face ID, nothing sent.
3. One GPS reading, if the guard accepted the consent screen and iOS allows it. Otherwise no position.
4. A checkpoint with a zone and no position: nothing is sent (the station would refuse it anyway).
5. The next counter (`counter + 1`; it never wraps around).
6. The scan report: checkpoint code, challenge, position, counter, time.
7. The signature: Face ID, checked by the Secure Enclave. Cancelled or failed: nothing is sent, the
   counter doesn't move, and the challenge stays for the next try.
8. The counter is saved in the Keychain. If that fails, nothing is sent.
9. The scan leaves. Only then does the phone count it as sent.
10. The station's answer: accepted (with any warning) or refused (with the reason). If the connection
    ends first, or no answer comes in 10 seconds, the guard is told the scan may not count and to scan
    again, and the phone connects again.

Why this order:

- The free, local check (the code's signature) comes before anything that costs the guard something or
  touches their privacy: a fake code never gets a position or a Face ID prompt. A guard who never sees
  Face ID for a fake code isn't trained to approve anything that shows up.
- Face ID comes last before sending, so the guard approves the exact scan that leaves.
- The counter is saved **before** the scan leaves: if the app is killed right after sending, it never
  uses that number again (the station would refuse a reused number as a replay). A cancelled Face ID
  uses no number.
- One scan at a time matches the station's one challenge per phone.

### Connections

- A paired phone connects when the app opens. Finding the station and opening the connection: 15 s at
  most; the handshake: 10 s (it asks for Face ID).
- Any error closes the connection. The next one is new, with a new handshake: after 2, 4, 8, 16, then
  every 30 seconds, and only while the app is on screen (no background mode).
- The phone waits for the guard to tap Connect, instead of trying again on its own, when:
  - Face ID was cancelled during the handshake (the guard said no);
  - the station closed the connection right after checking the phone (within its 10 s): it refused the
    phone, which may have been revoked. Nothing the phone can do changes that, and trying again every 30
    seconds would show Face ID again and again.
- A close after the station's 10 seconds means Face ID was too slow: the phone tries again normally.
- Pairing: the comparison code shows; the pairing (with the counter at 0) is saved only when the station
  says the supervisor approved, and before anything else. A rejected pairing saves nothing. A lost answer
  shows "The station's answer was lost" (see the secure link's known limits).

### Permissions and data (least privilege)

| What | When it is asked | If refused |
|---|---|---|
| Camera | The first scan (pairing code or checkpoint) | No scan; the app says where to turn it on |
| Local network | The first connection (iOS asks by itself) | No connection; the app says where to turn it on |
| Face ID | The first signature (the first handshake) | Nothing is signed: no connection, no scan |
| Location, "While Using the App" only | The first checkpoint scan, **after** the consent screen (docs/privacy-gdpr.md, section 7) | No position: nothing is sent at a checkpoint with a zone; elsewhere the scan is accepted with a warning |

- No "Always" location, no background mode: nothing runs when the app isn't on screen.
- Everything the app keeps is in the Keychain ("when unlocked, this device only", not synchronized). It
  writes no files and uses no `UserDefaults` (a required-reason API: none is used, see the privacy manifest).
- The app switcher shows a cover; no text can be copied; the system log marks values private.
- Settings › Unpair deletes the key, the pairing, the counter and the consent.

### Limits

| Limit | Value | Where |
|---|---|---|
| Time to find the station and open the connection | 15 s | `GuardController.connectTimeout` |
| Time for the handshake | 10 s | `Handshake.timeout` |
| Time for the station's answer to a scan | 10 s | `GuardController.answerTimeout` |
| Waits before connecting again | 2, 4, 8, 16, then 30 s | `GuardController.retryDelays` |
| Scans on their way | 1 | `GuardController.scan`, `PhoneLink` |
| A position's age, time to get one | 30 s, 10 s | `LocationReader.swift` |

### Known limits

- **The guard's name is typed on the phone** at pairing, and kept in the phone's Keychain with the pairing.
  The supervisor sees it before approving. docs/privacy-gdpr.md (section 2) says it is typed on the
  station and kept only there: the doc or the app has to change (team decision).
- **A station that closes the connection for another reason** (a crash) within 10 seconds of a handshake
  is taken for a refusal: the guard taps Connect.
- **A connection that dies without a sound while idle** is noticed at the next scan (no answer in 10 s):
  that scan may not count, and the guard scans again once connected.
- **Back from the background**, a scan that was waiting for its answer may be shown as "may not count"
  even if the answer is on its way: the guard scans again (the safe direction).
- **Deleting the app may not delete its Keychain items** (iOS doesn't promise either way): the guide says
  to unpair first.
- **Face ID set up again** (a face added or reset) stops the key for good: the guard unpairs, the
  supervisor revokes the old phone, and they pair again.
- **A free Apple ID** installs the app for 7 days only; then it is installed again from Xcode.
- **GPS can be faked** on a jailbroken phone or with a GPS spoofer; there is no jailbreak detection and no
  App Attest (J1, Elevation of privilege).
