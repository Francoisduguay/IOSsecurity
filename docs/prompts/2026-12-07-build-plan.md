QR Rounds: build plan for Claude Code

Written on 2026-12-07. This file is kept in the repo so the exact prompt is part of our prompt log (teacher's slide 20: "Journal des prompts commenté").

How to use it: in Claude Code, say "Read docs/prompts/2026-12-07-build-plan.md and do phase N". Do one phase per request. All phases go on one branch with a single pull request: after each phase, push and stop to wait for me. Paths are relative to the repo root.

1. Context

We are 5 Master 2 students. Project: "QR Rounds", an iPhone app for security guards doing patrol rounds. The guard scans a checkpoint QR code signed by the supervisor's Mac (the "station"), confirms with Face ID, and the iPhone sends a signed report (checkpoint, time, GPS) over an encrypted channel. The station checks everything and keeps the round log. Goal: a guard can only prove a visit by really being at the checkpoint.

The teacher's brief (a PDF, not in the repo) imposes the framework below. Slide numbers are given so you can cite them in docs and pull requests.

Architecture (slide 5): iPhone = sensor (camera, GPS, Face ID, keys in the Secure Enclave). Mac = central station: supervision, alerts, event log, encrypted backup. Encrypted and authenticated channel over the local Wi-Fi. The local network is not trusted. Devices pair with a QR code. Every message is signed and timestamped.
Secure Enclave (slide 16): keys are generated in the chip and never exported; Face ID authorizes each sensitive operation. CryptoKit toolbox: AES-GCM, SHA-256, HMAC, P-256 ECDSA, P-256 ECDH + HKDF. Golden rule: never invent your own cryptography.
Key exchange (slide 17): ECDH P-256, only public keys are exchanged, HKDF derives the AES-GCM session key. New (ephemeral) keys every session, so a stolen key can't decrypt the past. A fingerprint is compared via QR code, otherwise a man-in-the-middle is possible. Anti-replay: nonce, timestamp, counter.
Challenge-response (slide 18): the Mac sends a one-time random challenge, the iPhone signs it with its Secure Enclave key after Face ID, the Mac verifies it with the public key registered at pairing.
Defense in depth and Zero Trust (slide 15): always verify every message, even on a home network; least privilege (ask only for the iOS permissions really needed, when they are needed); fail secure (on error or doubt, lock instead of opening).
Data protection (slide 19): files with "Complete" protection; Keychain "ThisDeviceOnly" with access conditioned on Face ID; clipboard local to the device with automatic expiry; screen hidden in the app switcher; no secret or personal data in logs.
GDPR (slide 6): consent of the people concerned and minimized data for camera, microphone or location.
AI rules (slides 8 to 10): we keep a prompt log, review and understand every line, a human validates every merge, and all security code is tested. Forbidden: pasting secrets or real data, merging unreviewed crypto code, adding an unverified dependency, handing in work we can't explain. Pitfalls: hard-coded secrets, obsolete crypto (MD5, ECB, fixed IV, non-cryptographic randomness), made-up dependencies, unvalidated input, chatty logs, false confidence ("it compiles" is not "it's secure"). Loop: specify (requirement + threat) → generate → human review → test → attack.
Free Apple account (slide 4): no push notifications, iCloud or NFC. Installed apps expire after 7 days.
Graded deliverables (slide 20): Git repo with review history; security dossier (STRIDE + crypto choices); commented prompt log; cross-audit report and fixes; live demo and individual oral.

What exists already (read all of it before starting):

Core/ (Swift package, no dependencies): CheckpointCode (station-signed checkpoint QR codes), ScanReport / SignedScan / ScanDraft / SoftwareSigner (signed scan reports, phone side), ReplayGuard (timestamp, nonce, counter), ScanVerifier (station checks). 24 tests.
docs/J1-scope-and-stride.md, docs/J2-architecture.md, PROMPT_LOG.md, README.md, .github/pull_request_template.md.
The branch feature/signed-scans may not be merged into main yet.

A teammate works in parallel on these files. Do not create or edit them:

docs/privacy-gdpr.md: data inventory, consent screen text, retention period, iOS permission texts.
everything in docs/audit/: cross-audit plan, MASVS checklist, report template.

Link to them where useful. Where the apps need privacy texts or a retention period, put clear placeholders in one place, and use the real values if docs/privacy-gdpr.md exists when you start a phase.

2. Rules for every phase
Apple frameworks only: Foundation, CryptoKit, Security, LocalAuthentication, Network, SwiftUI, AVFoundation, CoreLocation, CoreImage, UserNotifications, os. No third-party packages, no Homebrew or other installs. If you're not sure an API exists or how it behaves, check the SDK headers or Apple's documentation. Never guess.
Crypto: CryptoKit primitives only. Randomness only from CryptoKit or SecRandomCopyBytes. Never reuse an AES-GCM nonce with the same key. Use a distinct domain label for every signature, MAC and key derivation. Follow known constructions and name them in the docs; don't invent new ones.
Validate every input from the network or a QR code (size, format, version, ranges) before using it. Check cheap things (size, format, message number) before expensive ones (signatures).
No keys, secrets, QR code contents, GPS positions or names in logs or print(). If a log is needed, use os.Logger and mark the values private.
Fail secure: on any error or doubt, refuse, show the reason, and close the connection if needed. Never "repair" a suspicious session.
No ! force unwraps, try! or fatalError in Core/Sources; avoid them in the apps too.
Security logic lives in Core as pure code with unit tests (cd Core && swift test). The apps only do UI and platform work (Keychain, Secure Enclave, camera, GPS, network).
Every security check gets tests, including edge cases and attacks. At the end of each phase, remove each new security check one at a time, confirm that at least one test fails, restore it, and report the results.
Tests and examples use made-up names and coordinates, never real personal data. Never commit secrets.
Keep the existing style: small types, doc comments that give the security reason in plain English, errors as Equatable enums with a one-sentence description. Write docs in the same language as the existing docs.
3. Workflow for every phase
Run git status and git fetch. The working tree must be clean, except for this file if it isn't committed yet (in that case, include it in your first commit).
Branch: all phases go on ONE branch, feature/qr-rounds-mvp. If it already exists, switch to it and pull. Otherwise create it from main if feature/signed-scans is merged into origin/main, or from feature/signed-scans if it isn't (the pull request then includes that work too; if an older pull request for feature/signed-scans is open, tell me so we can close it).
Tell me your plan in a few lines, then implement it.
Small commits with clear messages, made with my Git identity (the user.name and user.email already set in Git). If they aren't set, stop and ask me; never invent or change them. Don't add "Co-Authored-By" lines or "Generated with Claude Code" to the commits or to the pull request. cd Core && swift test must pass before every commit. In app phases, the app must also build with xcodebuild.
Update the docs listed for the phase, and the Progress list in README.md.
Add an entry to PROMPT_LOG.md: date; tool: Claude Code; prompt: "docs/prompts/2026-12-07-build-plan.md, phase N"; what you produced; what went wrong during the session and how it was fixed (failing tests, wrong API guesses, design changes); then two empty lines for us to fill in: "Our comments (what we checked, changed or rejected):" and "Reviewed by:".
Push with git push -u origin feature/qr-rounds-mvp. Never push to main, never force-push, never merge. If the push fails, stop and show me the error.
Only ONE pull request, to main. Open it at the end of phase 1, as a draft so nobody merges it early (gh pr create --draft if gh is installed and signed in; otherwise give me the link and tell me to choose "Create draft pull request"). Never open another one: later pushes update it. After each phase, add a section for that phase to its description (with gh pr edit, or give me the text to paste):
the requirement and threat addressed, with slide numbers;
what changed;
how to review: files in reading order, and what to check in each;
test and mutation-check results;
attacks tried and their results. After the last phase I ask for, tell me to mark it "Ready for review".
Stop and report: what was done, test results, the pull request link, what the reviewer must check, what I must test by hand, and a short explanation for the oral (what each new file does, the order of the checks and why). Then wait. Don't start the next phase until I ask.

To find where we are in a new session: read the README Progress list, git log on feature/qr-rounds-mvp, and the open pull request.

4. Phases

All phases go on the same branch, feature/qr-rounds-mvp, and the same pull request.

Phase 1: scan rules (Core)
Checkpoints get a serial (8 random bytes, as hex) and an optional zone (latitude, longitude, radius from 5 to 5000 m), both inside the signed QR payload. Validate names (1 to 60 characters, no control characters) and zones.
A station-side checkpoint registry: add, regenerate the code (new serial), remove, and make the QR text. The station only accepts checkpoints that are in its registry with the current serial: a deleted checkpoint, or an old printed or photographed code after regeneration, is refused.
Challenge-response for scans (slide 18): the station issues a 16-byte random challenge per phone (one outstanding challenge per phone; issuing a new one cancels the old one; valid for at most 5 minutes; single use). ScanReport gets a challenge field, so the guard signs it with the scan. The station refuses a challenge that is missing, unknown, expired, already used, or issued to another phone. A challenge is used up as soon as a correctly signed scan presents it, even if a later check fails.
Zone check: if the checkpoint has a zone, the scan must have a plausible GPS reading within radius + min(accuracy, 50 m). Outside → refused, with the distance. No GPS reading for a zoned checkpoint → refused (fail secure). Accuracy worse than 100 m → accepted with a warning. Checkpoints without a zone keep today's "no GPS" warning. Use the haversine formula; guard against NaN and rounding.
Station check order: (1) the guard's signature over the exact bytes received; (2) decode, version, plausible GPS; (3) replay checks and challenge, saving their state before going on; (4) checkpoint code signed by this station; (5) checkpoint in the registry with the current serial; (6) zone. Each new rejection gets a one-sentence description for the round log.
Tests for every new rule: accepted and refused cases; boundaries (exactly at the radius, the accuracy cap); challenge missing, reused, expired, from another phone, or replaced by a newer one; regenerated serial; deleted checkpoint; code from another station. Update the existing tests to the new fields without weakening what they prove. Mutation check.
Process: in .github/pull_request_template.md, add a "Requirement and threat (slide 10)" section, an "Attacks tried" section, and the six pitfalls of slide 9 as checkboxes. In README.md, make the Team table list all 5 members (leave the names empty).
Docs: J1 Spoofing row (a photo of a QR code scanned somewhere else → zone check, and the phone must be connected to the station; residual risk: GPS faked on a jailbroken phone). J2: rows for challenge-response and for checkpoint serials and zones.
Phase 2: secure link (Core)

Pure code, no networking: state machines that take the bytes received and return what to send, close or show. Both apps will use them.

Pairing QR code (prefix QRR1P.): the station's public signing key, its Bonjour service name, a one-time 16-byte secret, and an expiry (5 minutes). The station makes a new one after every pairing attempt. Parse it with size limits.
Connection handshake, used for EVERY connection (forward secrecy, slide 17). Follow the known pattern of signed ephemeral Diffie-Hellman over the full handshake transcript (the idea behind TLS 1.3's signature-based handshake and the SIGMA protocols), and say so in the docs.
Phone → station: protocol version, a new ephemeral P-256 ECDH public key, a 16-byte random nonce, a timestamp.
Station → phone: its new ephemeral ECDH public key, a 16-byte random challenge, a timestamp, and a signature with the long-term station key over the transcript hash. The phone checks it with the station key pinned from the pairing QR code. Wrong key → abort (fake Mac, man-in-the-middle).
Both sides derive one AES-256-GCM key per direction with HKDF-SHA256 from the ECDH shared secret (salt: the transcript hash; a distinct label per direction). The ephemeral private keys are dropped right after.
Phone → station, encrypted: the guard's identity (name, long-term public key) and the guard's signature over the transcript hash, which contains the station's challenge (challenge-response, slide 18; in the app this uses the Secure Enclave key, with Face ID). A known phone is checked against the key registered at pairing. An unknown key → abort. For a first pairing, this message also carries an HMAC-SHA256 over the transcript, made with the QR code's one-time secret (proof that the phone scanned the code). The station then shows a 6-digit comparison code derived from the transcript, the phone shows the same code, and the supervisor approves or rejects. The guard's key is registered only after approval. The secret works only once.
Timestamps must be within ±120 s. Versions and sizes are checked. Any failure closes the connection.
Secure channel after the handshake:
Frames: a 4-byte big-endian length, then the payload. Maximum 64 KiB, refused before reading the payload.
AES-256-GCM. The 12-byte nonce is the 64-bit message number padded with zeros; each direction has its own key, so a nonce never repeats under one key. The receiver only accepts the next expected number, so replayed, reordered or dropped messages are detected. The transcript hash is authenticated as additional data.
Every message is signed by its sender and carries a timestamp (slide 5). Station messages are signed with the station key; the signature covers a domain label, the transcript hash, the message number, the type, the timestamp and the body. The phone's scan message is already signed by the guard (the signed report contains its time and the station's challenge): count that as the message signature, so the guard isn't asked for Face ID twice. The receiver checks the signature and the timestamp (±120 s) before acting.
Messages from the station: pairing approved, pairing rejected, scan challenge, scan result (accepted or refused with the reason, plus the next challenge). Messages from the phone: scan.
Denial of service (slide 14): handshake timeout of 10 s, maximum frame size, a limit on simultaneous connections, one scan in flight per phone (the single-use challenge does this), cheap checks first.
Tests: a full in-memory run (pairing with approval, reconnection with new keys, several scans), plus these attacks: fake station key; swapped ephemeral keys (man-in-the-middle); wrong, expired or reused pairing secret; comparison codes equal on both sides; unknown phone; guard signature over the wrong challenge; replayed, reordered, modified or oversized frame; timestamp out of range; message signed with the wrong key; different session keys on every connection. Mutation check.
Docs: J2 rows for pairing, the handshake and the channel. J1 rows for Spoofing (fake Mac), Tampering (in transit) and Denial of service.
Phase 3: Mac app (station)

Before coding: if Station-macOS/ has no Xcode project, stop and give me click-by-click steps for my Xcode version (xcodebuild -version): macOS App template, product name QRRoundsStation, SwiftUI, Team: my Personal Team, an organization identifier I choose, saved in Station-macOS/ inside the repo, without creating a new Git repository; then add the local Core package (File › Add Package Dependencies › Add Local…), and the App Sandbox with incoming network connections (add outgoing only if needed). Wait until I say it's done.

Station key: created on first launch and kept in the Keychain (this device only). Show its fingerprint.
Checkpoints: add (name, and optionally a zone typed in: latitude, longitude, radius), regenerate the code, delete. Show each QR code (CoreImage), and print or export a PDF of all codes with their names.
Pairing: show the pairing QR code with its expiry, then the comparison code with Approve and Reject. List paired guards; revoke one.
Network: an NWListener advertising Bonjour _qrrounds._tcp, with peer-to-peer enabled, so it can work even if the Wi-Fi blocks devices from talking to each other. Limit simultaneous connections. All protocol logic comes from Core.
Round: the supervisor starts a round (checkpoints + time limit). Live log: time, guard, checkpoint, accepted or refused with the reason, warnings.
Alerts (slide 5): refused scan, checkpoint not visited before the time limit, phone disconnected during a round, rejected pairing. Shown in the app and as a macOS notification.
Encrypted backup (slide 5): checkpoints, paired guards and the log are saved in one file encrypted with AES-256-GCM, with the key in the Keychain (this device only), using atomic writes. Keep each accepted scan's signed bytes, so its signature can be checked again later (evidence against "I never did that round"). If the file can't be decrypted, don't overwrite it: show an error (fail secure). Delete log entries older than the retention period (one constant: the value from docs/privacy-gdpr.md if it exists, otherwise 30 days with a TODO).
No sensitive data in logs.
Docs: J2 (station components), J1 (Repudiation: stored evidence; Tampering: encrypted backup). Give me a list of manual tests.
Phase 4: iPhone app (guard)

Before coding: same as phase 3, for Guard-iOS/ (iOS App template, product name QRRoundsGuard, minimum iOS 16). Info.plist keys: camera, location when in use, Face ID, local network, and Bonjour services _qrrounds._tcp, with placeholder texts in one place (or the texts from docs/privacy-gdpr.md if it exists).

Guard key in the Secure Enclave (CryptoKit SecureEnclave.P256.Signing), with access control "private key usage" + "biometry current set" (Face ID for every signature; if the Face ID enrollment changes, the key stops working and the phone must pair again), accessible "when unlocked, this device only". Store the key's data representation in the Keychain (this device only). On the Simulator only (DEBUG builds), use SoftwareSigner and show a visible "Simulator: not secure" banner. A real device without a Secure Enclave refuses to run (fail secure).
Pairing screen: scan the pairing QR code, connect, show the comparison code, wait for approval.
Round screen: find the station (Bonjour, peer-to-peer, name from the pairing QR code), connect (Face ID for the handshake), then "Scan checkpoint": camera (AVFoundation QR scanning) → check the checkpoint code locally first (a fake is refused before Face ID) → one GPS reading → Face ID → signed scan with the current challenge → send → show accepted or refused with the reason. One scan at a time.
Keep the scan counter across restarts (Keychain, this device only).
Data protection (slide 19): files written with "Complete" protection; Keychain "this device only"; screen hidden in the app switcher; no clipboard use; no sensitive logs.
Least privilege (slide 15): ask for the camera at the first scan; ask for location ("While Using the App") at the first scan, after a consent screen (text from docs/privacy-gdpr.md, or a placeholder); no background modes.
Fail secure: if Face ID is cancelled or fails, nothing is sent. Any connection error means reconnecting with a new handshake.
Simulator only (DEBUG builds): a field to paste a QR code's text instead of using the camera.
Docs: J2 (phone components), J1 (Elevation of privilege: Face ID can't be skipped). Give me an on-device test list: install from Xcode with a free Apple ID, turn on Developer Mode on the iPhone, and remember the app expires after 7 days.
Phase 5: security dossier and demo
docs/J1-scope-and-stride.md: every STRIDE row complete (Information disclosure links to docs/privacy-gdpr.md), plus rows for: a photo of a QR code, a stolen phone, a fake Mac, replay, GPS faked on a jailbroken phone. Residual risks and the out-of-scope list.
docs/J2-architecture.md: Mermaid diagrams (architecture, pairing, connection handshake, one scan); the crypto table complete, with "where in the code" and "test that proves it"; a defense-in-depth table (slide 15 layers → our measures); a data-protection table (slide 19 items → our measures); a note on the known patterns we followed (slide 16).
docs/requirements.md: every requirement from section 1 of this file → where it's met (file, test, doc, pull request), or "not done", stated honestly.
docs/demo-runbook.md (J5): before the demo (reinstall within 7 days, Developer Mode, a network plan B such as the iPhone's hotspot, battery, printed codes, Face ID enrolled); the demo script: a normal round, then attacks that must be refused (fake QR code, a code scanned outside its zone, replay, modified message, fake Mac); who presents what (leave the names empty).
README.md: how to build and run both apps, and how to run the tests.
Phase 6 (if time allows): attack lab for the demo and the red team
In the station app, DEBUG builds only: an "Attack lab" panel that replays the last frame received from a phone, flips one byte in it, and resends a scan with an old challenge. Each attempt must be refused and appear in the log.
A small macOS command-line tool in the Core package, never shipped in the apps: forge-checkpoint prints a checkpoint QR code signed by a fake station key; fake-station advertises a station with the right name but a different key. The phone must refuse both.
Add these attacks to docs/demo-runbook.md.
