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
| `docs/` | The security dossier: [J1 scope and STRIDE](docs/J1-scope-and-stride.md), [J2 architecture and crypto choices](docs/J2-architecture.md), [requirements and where they are met](docs/requirements.md); the [demo runbook](docs/demo-runbook.md); [personal data and GDPR](docs/privacy-gdpr.md) |
| `docs/audit/` | The cross-audit (J4): plan, checklist and report template |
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
  - [x] Phase 5: security dossier ([J1](docs/J1-scope-and-stride.md), [J2](docs/J2-architecture.md), [requirements](docs/requirements.md)) and [demo runbook](docs/demo-runbook.md)
  - [ ] Phase 6 (if time allows): attack lab
- [x] J1: scope and STRIDE table
- [x] J2: architecture diagram and crypto choices
- [ ] J3: MVP running on the iPhone
- [ ] J4: cross-audit (OWASP MASVS)
- [ ] J5: defense

## Build and run

You need a Mac with macOS 14 or later and Xcode, and for the real tests an iPhone with Face ID on iOS 16
or later. A free Apple account is enough. The step-by-step guides, with a checklist and troubleshooting:
[`Station-macOS/SETUP.md`](Station-macOS/SETUP.md) and [`Guard-iOS/SETUP.md`](Guard-iOS/SETUP.md).

### Both apps in Xcode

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

### The guard app on a real iPhone

1. Set up Face ID on the iPhone first: the app makes its Face ID key at its first launch.
2. In Xcode, select the `QRRoundsGuard` target › Signing & Capabilities, and choose your own Team.
3. Connect the iPhone, choose it as the run destination, and press ⌘R.
4. The first time: turn on Developer Mode (Settings › Privacy & Security), then trust the developer
   (Settings › General › VPN & Device Management).
5. With a free Apple account the app stops opening after 7 days: press ⌘R again. Its key and pairing stay.

Then pair it with the station (the station's **Pair a phone** screen) and follow part B of
[`Guard-iOS/MANUAL-TESTS.md`](Guard-iOS/MANUAL-TESTS.md).

## Running the tests (on a Mac with Xcode)

```sh
cd Core
swift test
```

Expected result: `Executed 257 tests, with 0 failures`. To run some of them, for example the attack tests
on the secure link: `swift test --filter SecureLinkTests`. The apps' own tests are manual:
[`Station-macOS/MANUAL-TESTS.md`](Station-macOS/MANUAL-TESTS.md) and
[`Guard-iOS/MANUAL-TESTS.md`](Guard-iOS/MANUAL-TESTS.md).

## Team rules

1. Every change goes through a pull request, reviewed and approved by another team member.
2. No secrets (keys, passwords, tokens) in Git or in AI tools.
3. Crypto and security code is never merged without a review and passing unit tests.
4. Every new dependency is checked before it is added. `Core` currently has none: only Apple's CryptoKit.
5. Every AI prompt is logged in `PROMPT_LOG.md`.
