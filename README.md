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
| Red team (rotates each milestone) | Soyer Sunny |

## Repository layout

| Folder / file | Contents |
|---|---|
| `Core/` | Swift package with the security code shared by both apps, plus its unit tests |
| `docs/` | Milestone documents (J1 scope and STRIDE, J2 architecture) |
| `docs/prompts/` | Long prompts given to AI tools, kept word for word |
| `PROMPT_LOG.md` | Every AI prompt we used, and who reviewed the result |
| `Station-macOS/` | The Mac app (station): included Xcode project, sources, setup and manual tests. Built and run on macOS: see [`Station-macOS/README.md`](Station-macOS/README.md) |
| `Guard-iOS/` | The iPhone app (guard): included Xcode project, sources, setup and manual tests. Tested in the Simulator: see [`Guard-iOS/README.md`](Guard-iOS/README.md) |

## Progress

- [x] Repository, team rules, prompt log
- [x] First security feature: signed checkpoint QR codes, with unit tests
- [x] Signed scan reports with replay protection (timestamp, nonce, counter) and the station's scan verifier, with unit tests
- Build plan ([`docs/prompts/2026-12-07-build-plan.md`](docs/prompts/2026-12-07-build-plan.md)): one branch and one pull request per phase, from `main`
  - [x] Phase 1: scan rules in Core (checkpoint serials and zones, checkpoint registry, one-time scan challenges, zone check, station check order), with unit tests
  - [x] Phase 2: secure link in Core (pairing QR code, signed ephemeral ECDH handshake, encrypted channel, phone and station state machines), with unit tests
  - [ ] Phase 3: Mac app (station). Built and launched on macOS; pairing, an accepted scan and a completed round were observed with the iPhone Simulator. The complete [manual test suite](Station-macOS/MANUAL-TESTS.md) remains to be signed off.
  - [ ] Phase 4: iPhone app (guard). Built and tested in the Simulator with the Mac station. Camera, Face ID, Secure Enclave and the [physical-device manual tests](Guard-iOS/MANUAL-TESTS.md) remain to be verified.
  - [ ] Phase 5: security dossier and demo
  - [ ] Phase 6 (if time allows): attack lab
- [ ] J1: scope and STRIDE table
- [ ] J2: architecture diagram and crypto choices
- [ ] J3: MVP running on the iPhone
- [ ] J4: cross-audit (OWASP MASVS)
- [ ] J5: defense

## Running both apps in Xcode

The Xcode projects, shared schemes and app sources are included in Git. Each developer must
select their own signing Team in Signing & Capabilities (see the app setup guides).

Close the standalone project windows, then open the shared workspace from the repository root:

```sh
open IOSsecurity.xcworkspace
```

The workspace contains both Xcode projects and resolves their shared local `Core` package together.
Select scheme `QRRoundsStation` with destination `My Mac` to run the station, then
`QRRoundsGuard` with an iPhone Simulator destination to run the guard app.
Keep both apps running to test pairing and scans. Simulator builds use the Debug-only software key;
Face ID and Secure Enclave behavior must be checked on a physical iPhone.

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
