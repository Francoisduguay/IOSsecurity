# J2: architecture and crypto choices

## Diagram

The components, and where they live. Everything in Core is unit-tested; the apps draw screens and move
bytes. The secure link's message diagram (pairing, then scans) is in
[Secure link](#secure-link-phase-2) below.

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

## Crypto choices

| Choice | Protects against | Why this choice | Status |
|---|---|---|---|
| Mac-signed checkpoint QR codes (ECDSA P-256) | Fake QR codes (spoofing) | Built into CryptoKit, no extra dependency; the phone only needs the Mac's public key | Done |
| Pairing QR code (`QRR1P.`: station public key, Bonjour name, 16-byte one-time secret, 5-minute expiry), HMAC-SHA256 proof of the secret, 6-digit comparison code on both screens, supervisor approval | A phone pairing without being in front of the station; a photographed pairing code; a fake Mac at the first pairing; a phone nobody approved (spoofing) | The phone learns the station's key from the screen it points at and pins it: the screen is the starting point of trust, so the code needs no signature. The secret proves the phone scanned that screen: HMAC-SHA256 (RFC 2104) keyed with the secret, over a label, the handshake transcript and the guard's key, so a proof only works for one connection and one key; checked in constant time by CryptoKit. One attempt per code, whatever the result, then a new code. The comparison code comes from the session keys (HKDF), so the supervisor can check that the request on screen is the phone in front of them. The guard's key is registered only when the supervisor presses Approve (within 2 minutes) | Done in Core (`PairingCode.swift`, `PairingOffers.swift`, `PairedGuards.swift`, `StationLink.swift`) |
| Handshake for every connection: signed ephemeral ECDH P-256 over the transcript, the pattern of the TLS 1.3 handshake and of SIGMA; key schedule HKDF-SHA256 | A fake Mac; a man-in-the-middle swapping keys; an unknown phone; a phone replaying an old handshake signature (spoofing); recorded traffic decrypted later if a long-term key leaks | Known construction, no new crypto. The station signs the hash of the whole conversation so far (transcript: both ephemeral keys, both random values, both times, its own long-term key) with its long-term key; the phone checks it with the pinned key. The guard signs the same transcript, which holds the station's fresh 16-byte challenge: challenge-response (slide 18). Session keys: HKDF-SHA256 (RFC 5869), salt = transcript hash, one AES-256 key per direction, distinct labels. Ephemeral private keys are never stored, so each connection has new keys and a later key leak doesn't decrypt old traffic (forward secrecy) | Done in Core (`Handshake.swift`, `PhoneLink.swift`, `StationLink.swift`) |
| Encrypted channel: AES-256-GCM, nonce = 64-bit message number padded with zeros, transcript hash as additional authenticated data; every station message signed and timestamped | Messages read, changed, replayed, reordered or dropped on the network, or moved to another connection (tampering, information disclosure) | AES-GCM with a deterministic nonce (NIST SP 800-38D, section 8.2.1): each direction has its own key and counts from 0, so a nonce is never used twice with a key. Only the next message number is accepted, checked before decrypting. Station messages are also signed with the station's key (label, transcript, number, type, time, body) and carry the time (±120 s); a phone's scan counts as signed by the guard's scan signature | Done in Core (`SecureChannel.swift`) |
| Frames and limits: 4-byte big-endian length, 64 KiB at most, refused from the header; 16 connections; 10 s to finish a handshake; one scan at a time per phone | Denial of service (slide 14): huge frames, many idle connections, slow handshakes, a flood of scans | Cheap checks first: frame size from the header, then version, size and type, then time, and signatures last. Each scan must answer the challenge sent with the previous answer, so a phone has one scan in flight | Done in Core (`Frame.swift`, `StationLink.swift`, `PhoneLink.swift`) |
| Scan reports signed by the guard's phone (ECDSA P-256, `QRR1-SCAN` label) | Modified scans (tampering), "I never did that round" (repudiation) | Same algorithm as the QR codes. The station checks the exact bytes received and never re-encodes the JSON; the label stops a signature being reused for something else | Done in Core (`ScanReport.swift`, `ScanVerifier.swift`), with a software key for tests |
| Secure Enclave key (P-256) signing each handshake and each scan, unlocked by Face ID: access control "private key usage" + "biometry current set", "when unlocked, this device only" | Skipping Face ID (elevation of privilege); a copied or stolen key; "it wasn't me" (repudiation) | The private key is made in the chip and never leaves it: CryptoKit gives an encrypted blob (`dataRepresentation`), kept in the Keychain, that only this iPhone's Secure Enclave can use. The chip checks Face ID at each signature, not an `if` in the app; a new `LAContext` each time, so a Face ID is never reused. "Biometry current set": a face added later stops the key for good, and the guard pairs again. Same algorithm as before (ECDSA P-256), so the station doesn't change | Written (`Guard-iOS/AppSources/GuardKeys.swift`), never built. In Core, tested with a software signer that can be "cancelled" (`GuardControllerTests`) |
| Nonce + timestamp + counter | Replay of a recorded scan | Timestamp: a recording only works for ±120 s. Nonce: the same scan can't be accepted twice in that window. Counter: old scans are refused for good, and gaps show scans that never arrived. One memory per phone | Done (`ReplayGuard.swift`) |
| One-time challenge per scan (challenge-response, slide 18): the station sends each phone 16 random bytes, and the guard signs them inside the scan report | Replay of a recorded scan; a scan prepared in advance; a scan made while not connected to the station | The known challenge-response pattern of slide 18, using the guard's existing scan signature: no new crypto. One outstanding challenge per phone (a new one cancels the old one), valid 5 minutes, single use. It is used up as soon as a correctly signed scan presents it, even if a later check refuses the scan, but a scan with a bad signature can't use it up. A challenge is not a secret (useless without the guard's key), so a plain lookup is fine | Done in Core (`ScanChallenges.swift`, `ScanVerifier.swift` check 3). Sent over the secure link: the first one when the phone connects, then one with every scan result (`StationLink.swift`) |
| Checkpoint serial (8 random bytes, hex) and optional zone (center, radius 5 to 5000 m) inside the station-signed QR payload, and a station-side checkpoint registry | An old printed or photographed code after a regeneration; a deleted checkpoint; a photo of the code scanned somewhere else (spoofing) | Serial and zone are covered by the station's ECDSA signature, so nobody can edit them. The station only accepts checkpoints in its registry with their current serial. Zone check: haversine distance ≤ radius + min(GPS accuracy, 50 m), with 1 mm of slack for rounding; no GPS position at a checkpoint with a zone → refused (fail secure); accuracy worse than 100 m → accepted with a warning. Names and zones are validated when created and when read from a QR code | Done in Core (`Checkpoint.swift`, `CheckpointRegistry.swift`, `GeoDistance.swift`, `ScanVerifier.swift` checks 5 and 6) |
| Station backup: one file, AES-256-GCM with a random 96-bit nonce for every save, the header (`QRR1-BACKUP` label and version) as additional authenticated data; 256-bit key from CryptoKit, in the data protection keychain | The saved log, paired phones and checkpoints read or changed on the Mac (tampering, information disclosure); deleting it to erase the log (repudiation) | CryptoKit's AES-GCM, no new construction. Random nonces (NIST SP 800-38D, section 8.2.2) because the same key encrypts every save, across launches, and a counter would have to be stored safely; with random nonces one key may encrypt up to 2^32 files (section 8.3), and the station saves at most about once a second. The header in the additional data means a file of another kind or version can't pass for this one. Order when reading: size, label, version, tag, then the contents' own checks. A file that can't be read is never overwritten | Done in Core (`BackupFile.swift`, `StationBackup.swift`), tested; the Keychain part is in the app (never built yet) |
| Station keys (P-256 signing key, AES-256 backup key) in the data protection keychain: `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, not synchronizable | Keys copied with the Mac's files or its backups, or synced to iCloud | "This device only" keeps them out of backups and off other Macs. New keys only on the very first launch (no keys and no backup file): otherwise the station stops and says why, rather than making keys silently, which would cut off every phone | Written (`Station-macOS/AppSources/KeychainStore.swift`), never built |
| Key fingerprint: SHA-256 of the public key (X9.63), first 16 bytes in hex, in groups of 4 | Comparing two keys by eye: the station's on the phone, a phone's on the station | The usual form (like SSH and Signal). 128 bits are far beyond a search for another key with the same fingerprint. The short form (the first 4 hex digits) only names the Bonjour service; it is not a security check: the handshake checks the whole key | Done in Core (`KeyFingerprint.swift`) |
| Random values (nonces, challenges, serials) only from CryptoKit's secure generator | Predictable values (slide 9: non-cryptographic randomness) | One small helper, so there is one place to review | Done (`SecureRandom.swift`) |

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

```mermaid
sequenceDiagram
    participant P as Guard's iPhone
    participant S as Station (Mac)
    Note over P,S: First pairing only: the phone scans the pairing QR code on the station's screen<br/>(station key, Bonjour name, 16-byte secret, expiry)
    P->>S: Hello: version, ephemeral key, 16 random bytes, time
    Note over S: Checks: size, version, type, time ±120 s, key
    S->>P: StationHello: ephemeral key, 16-byte challenge, time,<br/>signature over the transcript hash
    Note over P: Checks the signature with the pinned station key.<br/>Derives the keys (HKDF), drops its ephemeral key.<br/>Face ID: signs the transcript with the guard key.
    P->>S: Encrypted: name, guard key, guard's signature,<br/>pairing proof (first pairing only)
    alt First pairing
        Note over P,S: Both screens show the same 6-digit code
        Note over S: Supervisor compares, then Approve (within 2 min)
        S->>P: Encrypted and signed: pairing approved
    end
    S->>P: Encrypted and signed: scan challenge (16 bytes)
    loop Every scan, one at a time
        P->>S: Encrypted: signed scan, answering the challenge
        S->>P: Encrypted and signed: result + next challenge
    end
```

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
  keep the 16 connection slots busy, 10 seconds at a time. The apps can add a per-address limit (phase 3).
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

> The Mac app's code has never been built: it was written without a Mac. `Station-macOS/SETUP.md`
> creates the Xcode project. Everything in this section that is in Core is unit-tested.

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

- **Never built.** The Mac app has not been compiled or run; `Station-macOS/SETUP.md` has a first-build
  checklist, and `Station-macOS/MANUAL-TESTS.md` the tests to run.
- **Each save rewrites the whole file.** Fine for one site and 60 days of entries. A paired phone that
  sends a flood of accepted scans makes the station save once per scan; the supervisor can revoke it.
- **Up to one second of other events** (connections, refused scans) can be lost if the Mac crashes. Accepted
  scans and the supervisor's actions are saved before their answers.
- **Alerts are not saved**; the log, which has every one of them, is.
- **The station's own lines are not signed.** A scan's evidence is (by the guard's phone), but the times
  and refusals the station writes are only as trustworthy as the Mac.
- **Times are the Mac's clock.**

## Guard app (phase 4)

> The iPhone app's code has never been built: it was written without a Mac. `Guard-iOS/SETUP.md`
> creates the Xcode project, and `Guard-iOS/MANUAL-TESTS.md` lists the tests to run on an iPhone.
> Everything in this section that is in Core is unit-tested (`GuardControllerTests`).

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

- **Never built.** The app has not been compiled or run; `Guard-iOS/SETUP.md` has a first-build checklist.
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
