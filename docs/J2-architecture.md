# J2: architecture and crypto choices

## Diagram

To do: iPhone ↔ Mac diagram (pairing, then scans).

## Crypto choices

| Choice | Protects against | Why this choice | Status |
|---|---|---|---|
| Mac-signed checkpoint QR codes (ECDSA P-256) | Fake QR codes (spoofing) | Built into CryptoKit, no extra dependency; the phone only needs the Mac's public key | Done |
| Pairing by QR code, with a fingerprint check | | | To do |
| ECDH P-256 + HKDF → AES-GCM session keys | | | To do |
| Scan reports signed by the guard's phone (ECDSA P-256, `QRR1-SCAN` label) | Modified scans (tampering), "I never did that round" (repudiation) | Same algorithm as the QR codes. The station checks the exact bytes received and never re-encodes the JSON; the label stops a signature being reused for something else | Done in Core (`ScanReport.swift`, `ScanVerifier.swift`), with a software key for tests |
| Secure Enclave key signing each scan, unlocked by Face ID | | | To do |
| Nonce + timestamp + counter | Replay of a recorded scan | Timestamp: a recording only works for ±120 s. Nonce: the same scan can't be accepted twice in that window. Counter: old scans are refused for good, and gaps show scans that never arrived. One memory per phone | Done (`ReplayGuard.swift`) |
| One-time challenge per scan (challenge-response, slide 18): the station sends each phone 16 random bytes, and the guard signs them inside the scan report | Replay of a recorded scan; a scan prepared in advance; a scan made while not connected to the station | The known challenge-response pattern of slide 18, using the guard's existing scan signature: no new crypto. One outstanding challenge per phone (a new one cancels the old one), valid 5 minutes, single use. It is used up as soon as a correctly signed scan presents it, even if a later check refuses the scan, but a scan with a bad signature can't use it up. A challenge is not a secret (useless without the guard's key), so a plain lookup is fine | Done in Core (`ScanChallenges.swift`, `ScanVerifier.swift` check 3). To do: send it to the phone over the secure link (phase 2) |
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
