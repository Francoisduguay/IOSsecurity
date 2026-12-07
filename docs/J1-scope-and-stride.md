# J1: scope and threat model (STRIDE)

## Goal

A guard must prove they were physically at each checkpoint of a round.

## In scope

- iPhone app (guard): scans checkpoint QR codes, asks for Face ID, sends signed scan reports
- Mac app (station): issues signed checkpoint QR codes, pairs phones, verifies scans, shows the round log
- The link between the iPhone and the Mac (local network)

## Out of scope

- To fill in (for example: cloud backend, Android, jailbroken phones)

## Assets to protect

- Integrity of the round log: who was where, and when
- The station's signing key and the guard's signing key
- The guards' GPS positions (privacy)

## STRIDE

| Threat | Example in our app | Mitigation | Status |
|---|---|---|---|
| Spoofing | Fake checkpoint QR code | Checkpoint QR codes signed by the station (ECDSA P-256), verified by the phone and the station | Done: `Core/Sources/QRRoundsCore/CheckpointCode.swift` |
| Spoofing | A fake Mac on the Wi-Fi pretends to be the station; a man-in-the-middle swaps the handshake keys; a phone that never paired, or an attacker's phone claiming a guard's key, connects to the station; someone pairs with a photographed pairing code | **Pairing:** the phone takes the station's public key from the pairing QR code on the station's screen and pins it; it proves it scanned that screen with an HMAC of the code's one-time secret (one attempt per code, 5 minutes); both screens show a 6-digit comparison code and the supervisor approves before the guard's key is registered. **Every connection:** signed ephemeral ECDH handshake (TLS 1.3 / SIGMA pattern): the station signs the transcript with its long-term key, checked with the pinned key; the guard signs the same transcript, which holds the station's fresh challenge, with the key registered at pairing | Done in Core: `PairingCode.swift`, `PairingOffers.swift`, `Handshake.swift`, `PhoneLink.swift`, `StationLink.swift`; attacks tested in `SecureLinkTests.swift`. **Residual risk:** someone who can change the station's screen (physical access) can make a phone pin a fake key |
| Spoofing | A photo of a checkpoint QR code scanned somewhere else (at home, in the car), or an old printed code | **Zone check:** a checkpoint can have a zone (center and radius, 5 to 5000 m) inside its signed QR code; the scan's GPS position must be within radius + min(accuracy, 50 m) (haversine distance), and at a checkpoint with a zone a scan without a GPS position is refused. **The phone must be connected to the station:** every scan must answer a one-time challenge (16 random bytes, single use, valid 5 minutes) that the station sent to that phone (challenge-response, slide 18). **Old and deleted codes:** regenerating a code gives it a new serial, and the station only accepts checkpoints in its registry with their current serial | Done in Core: `Checkpoint.swift`, `CheckpointRegistry.swift`, `ScanChallenges.swift`, `GeoDistance.swift`, `ScanVerifier.swift` (checks 3, 5 and 6); the challenges travel over the secure link (`StationLink.swift`). **Residual risk:** GPS faked on a jailbroken phone (or with a GPS spoofer) defeats the zone check; checkpoints without a zone only record the position; GPS is often poor indoors, so an indoor checkpoint needs a larger radius or no zone |
| Tampering | Scan report modified in transit; a recorded scan sent again (replay) | Each scan report is signed by the guard's phone (ECDSA P-256 over the exact bytes, with a `QRR1-SCAN` label): the station refuses any change. Replay protection: timestamp (±120 s), nonce, a per-phone counter, and a one-time challenge from the station signed inside the report, so a recorded scan can't be accepted twice | Signing and replay protection done in Core: `ScanReport.swift`, `ReplayGuard.swift`, `ScanVerifier.swift`. To do in the iOS app: key in the Secure Enclave, Face ID for each signature |
| Tampering | A message between the phone and the station is changed, replayed, reordered or dropped on the Wi-Fi, or moved to another connection | Encrypted channel: AES-256-GCM, one key per direction, new keys for every connection, the transcript hash as additional data; every message is numbered and only the next number is accepted; station messages are also signed and timestamped (±120 s). Any error closes the connection: the phone reconnects with a new handshake | Done in Core: `SecureChannel.swift`, `PhoneLink.swift`, `StationLink.swift`; tested in `SecureChannelTests.swift` and `SecureLinkTests.swift` |
| Repudiation | "I never did that round" | Only the guard's phone can sign its scans (the station knows its public key from pairing), so a signed scan proves that phone made it. Face ID will tie the signature to the guard | Signing done in Core (`SoftwareSigner` is for tests and the Simulator only). To do in the iOS app: Secure Enclave key + Face ID for each signature |
| Information disclosure | GPS positions in logs | | To do |
| Information disclosure | Someone on the Wi-Fi reads the scans (positions, names) | Everything after the two hellos is encrypted (AES-256-GCM). The keys come from ephemeral ECDH, so a stolen long-term key doesn't decrypt recorded traffic (forward secrecy) | Done in Core: `Handshake.swift`, `SecureChannel.swift` |
| Denial of service | Huge messages, many idle connections, slow handshakes, a flood of scans, pairing codes used up by someone on the Wi-Fi | Frames of 64 KiB at most, refused from their 4-byte header; 16 connections at most; 10 s to finish a handshake; 2 minutes to approve a pairing; one scan in flight per phone (each scan needs the challenge sent with the previous answer); cheap checks (size, format, time) before signatures | Done in Core: `Frame.swift`, `StationLink.swift`, `PhoneLink.swift`. **Residual risk:** anyone on the Wi-Fi can use up pairing codes and keep the 16 slots busy; the station shows it, and the Mac app can add a per-address limit (phase 3) |
| Elevation of privilege | Skipping Face ID | | To do |
