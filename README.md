# QR Rounds: anti-fraud patrol rounds

Security course project. During a patrol round, a guard's iPhone must prove the guard was
physically at each checkpoint. The guard scans a QR code signed by the supervisor's Mac,
confirms with Face ID, and the phone sends a signed report over an encrypted channel.
The Mac verifies everything and shows a live round log.

## Team

| Role | Name |
|---|---|
| Project lead | Jesy Crouvisier |
| Security architect | Francois Duguay, Maria Khvatova |
| iOS developer | Yahya Hijazi |
| macOS developer | |
| Red team (rotates each milestone) | Soyer Sunny |

## Repository layout

| Folder / file | Contents |
|---|---|
| `Core/` | Swift package with the security code shared by both apps, plus its unit tests |
| `docs/` | Milestone documents (J1 scope and STRIDE, J2 architecture) |
| `docs/prompts/` | Long prompts given to AI tools, kept word for word |
| `PROMPT_LOG.md` | Every AI prompt we used, and who reviewed the result |
| `Station-macOS/` | The Mac app (station): its sources, a setup guide and the manual tests. **Never built yet**: see [`Station-macOS/README.md`](Station-macOS/README.md) |
| `Guard-iOS/` | The iPhone app (guard): its sources, a setup guide and the manual tests. **Never built yet**: see [`Guard-iOS/README.md`](Guard-iOS/README.md) |

## Progress

- [x] Repository, team rules, prompt log
- [x] First security feature: signed checkpoint QR codes, with unit tests
- [x] Signed scan reports with replay protection (timestamp, nonce, counter) and the station's scan verifier, with unit tests
- Build plan ([`docs/prompts/2026-12-07-build-plan.md`](docs/prompts/2026-12-07-build-plan.md)): one branch and one pull request per phase, from `main`
  - [x] Phase 1: scan rules in Core (checkpoint serials and zones, checkpoint registry, one-time scan challenges, zone check, station check order), with unit tests
  - [x] Phase 2: secure link in Core (pairing QR code, signed ephemeral ECDH handshake, encrypted channel, phone and station state machines), with unit tests
  - [ ] Phase 3: Mac app (station). The station's logic is in Core, with unit tests (round log, rounds, alerts, evidence checks, encrypted backup). The app's SwiftUI code is written but **has never been built** (no Mac yet): build it with [`Station-macOS/SETUP.md`](Station-macOS/SETUP.md), then tick this box
  - [ ] Phase 4: iPhone app (guard). The phone's logic is in Core, with unit tests (pairing, reconnecting after any error, one scan at a time, fake codes refused before GPS and Face ID, the counter saved before a scan leaves). The app's code (Secure Enclave key with Face ID, Keychain, camera, GPS, network, screens) is written but **has never been built** (no Mac yet): build it with [`Guard-iOS/SETUP.md`](Guard-iOS/SETUP.md), run [`Guard-iOS/MANUAL-TESTS.md`](Guard-iOS/MANUAL-TESTS.md) on an iPhone, then tick this box
  - [ ] Phase 5: security dossier and demo
  - [ ] Phase 6 (if time allows): attack lab
- [ ] J1: scope and STRIDE table
- [ ] J2: architecture diagram and crypto choices
- [ ] J3: MVP running on the iPhone
- [ ] J4: cross-audit (OWASP MASVS)
- [ ] J5: defense

## Running the tests (on a Mac with Xcode)

```sh
cd Core
swift test
```

Expected result: `Executed 257 tests, with 0 failures`.

## Team rules

1. Every change goes through a pull request, reviewed and approved by another team member.
2. No secrets (keys, passwords, tokens) in Git or in AI tools.
3. Crypto and security code is never merged without a review and passing unit tests.
4. Every new dependency is checked before it is added. `Core` currently has none: only Apple's CryptoKit.
5. Every AI prompt is logged in `PROMPT_LOG.md`.
