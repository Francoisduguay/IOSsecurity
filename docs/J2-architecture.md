# J2: architecture and crypto choices

## Diagram

To do: iPhone ↔ Mac component diagram. The secure link's message diagram (pairing, then scans) is in [Secure link](#secure-link-phase-2) below.

## Crypto choices

| Choice | Protects against | Why this choice | Status |
|---|---|---|---|
| Mac-signed checkpoint QR codes (ECDSA P-256) | Fake QR codes (spoofing) | Built into CryptoKit, no extra dependency; the phone only needs the Mac's public key | Done |
| Pairing QR code (`QRR1P.`: station public key, Bonjour name, 16-byte one-time secret, 5-minute expiry), HMAC-SHA256 proof of the secret, 6-digit comparison code on both screens, supervisor approval | A phone pairing without being in front of the station; a photographed pairing code; a fake Mac at the first pairing; a phone nobody approved (spoofing) | The phone learns the station's key from the screen it points at and pins it: the screen is the starting point of trust, so the code needs no signature. The secret proves the phone scanned that screen: HMAC-SHA256 (RFC 2104) keyed with the secret, over a label, the handshake transcript and the guard's key, so a proof only works for one connection and one key; checked in constant time by CryptoKit. One attempt per code, whatever the result, then a new code. The comparison code comes from the session keys (HKDF), so the supervisor can check that the request on screen is the phone in front of them. The guard's key is registered only when the supervisor presses Approve (within 2 minutes) | Done in Core (`PairingCode.swift`, `PairingOffers.swift`, `PairedGuards.swift`, `StationLink.swift`) |
| Handshake for every connection: signed ephemeral ECDH P-256 over the transcript, the pattern of the TLS 1.3 handshake and of SIGMA; key schedule HKDF-SHA256 | A fake Mac; a man-in-the-middle swapping keys; an unknown phone; a phone replaying an old handshake signature (spoofing); recorded traffic decrypted later if a long-term key leaks | Known construction, no new crypto. The station signs the hash of the whole conversation so far (transcript: both ephemeral keys, both random values, both times, its own long-term key) with its long-term key; the phone checks it with the pinned key. The guard signs the same transcript, which holds the station's fresh 16-byte challenge: challenge-response (slide 18). Session keys: HKDF-SHA256 (RFC 5869), salt = transcript hash, one AES-256 key per direction, distinct labels. Ephemeral private keys are never stored, so each connection has new keys and a later key leak doesn't decrypt old traffic (forward secrecy) | Done in Core (`Handshake.swift`, `PhoneLink.swift`, `StationLink.swift`) |
| Encrypted channel: AES-256-GCM, nonce = 64-bit message number padded with zeros, transcript hash as additional authenticated data; every station message signed and timestamped | Messages read, changed, replayed, reordered or dropped on the network, or moved to another connection (tampering, information disclosure) | AES-GCM with a deterministic nonce (NIST SP 800-38D, section 8.2.1): each direction has its own key and counts from 0, so a nonce is never used twice with a key. Only the next message number is accepted, checked before decrypting. Station messages are also signed with the station's key (label, transcript, number, type, time, body) and carry the time (±120 s); a phone's scan counts as signed by the guard's scan signature | Done in Core (`SecureChannel.swift`) |
| Frames and limits: 4-byte big-endian length, 64 KiB at most, refused from the header; 16 connections; 10 s to finish a handshake; one scan at a time per phone | Denial of service (slide 14): huge frames, many idle connections, slow handshakes, a flood of scans | Cheap checks first: frame size from the header, then version, size and type, then time, and signatures last. Each scan must answer the challenge sent with the previous answer, so a phone has one scan in flight | Done in Core (`Frame.swift`, `StationLink.swift`, `PhoneLink.swift`) |
| Scan reports signed by the guard's phone (ECDSA P-256, `QRR1-SCAN` label) | Modified scans (tampering), "I never did that round" (repudiation) | Same algorithm as the QR codes. The station checks the exact bytes received and never re-encodes the JSON; the label stops a signature being reused for something else | Done in Core (`ScanReport.swift`, `ScanVerifier.swift`), with a software key for tests |
| Secure Enclave key signing each scan, unlocked by Face ID | | | To do |
| Nonce + timestamp + counter | Replay of a recorded scan | Timestamp: a recording only works for ±120 s. Nonce: the same scan can't be accepted twice in that window. Counter: old scans are refused for good, and gaps show scans that never arrived. One memory per phone | Done (`ReplayGuard.swift`) |
| One-time challenge per scan (challenge-response, slide 18): the station sends each phone 16 random bytes, and the guard signs them inside the scan report | Replay of a recorded scan; a scan prepared in advance; a scan made while not connected to the station | The known challenge-response pattern of slide 18, using the guard's existing scan signature: no new crypto. One outstanding challenge per phone (a new one cancels the old one), valid 5 minutes, single use. It is used up as soon as a correctly signed scan presents it, even if a later check refuses the scan, but a scan with a bad signature can't use it up. A challenge is not a secret (useless without the guard's key), so a plain lookup is fine | Done in Core (`ScanChallenges.swift`, `ScanVerifier.swift` check 3). Sent over the secure link: the first one when the phone connects, then one with every scan result (`StationLink.swift`) |
| Checkpoint serial (8 random bytes, hex) and optional zone (center, radius 5 to 5000 m) inside the station-signed QR payload, and a station-side checkpoint registry | An old printed or photographed code after a regeneration; a deleted checkpoint; a photo of the code scanned somewhere else (spoofing) | Serial and zone are covered by the station's ECDSA signature, so nobody can edit them. The station only accepts checkpoints in its registry with their current serial. Zone check: haversine distance ≤ radius + min(GPS accuracy, 50 m), with 1 mm of slack for rounding; no GPS position at a checkpoint with a zone → refused (fail secure); accuracy worse than 100 m → accepted with a warning. Names and zones are validated when created and when read from a QR code | Done in Core (`Checkpoint.swift`, `CheckpointRegistry.swift`, `GeoDistance.swift`, `ScanVerifier.swift` checks 5 and 6) |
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
  The phone app can try a normal connection after a pairing that ended without an answer (phase 4); otherwise
  the supervisor revokes the phone and pairs it again.
- **Clocks** must be within 2 minutes of each other.
- **Memory:** Swift doesn't promise to wipe a key from memory when it is dropped. Ephemeral keys are not
  stored after the handshake, but their bytes may stay in memory until reused.
