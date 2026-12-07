# QR Rounds Guard (iPhone app)

> **Status: never built.** This code was written without a Mac, so it has never been compiled or run.
> Follow [SETUP.md](SETUP.md) to create the Xcode project and install it on an iPhone, then run
> [MANUAL-TESTS.md](MANUAL-TESTS.md). All the security logic is in `Core/` and is unit-tested
> (`cd Core && swift test`).

The guard's iPhone: it pairs once with the station, then, at each checkpoint of a round, reads the
checkpoint's QR code, the position once, asks for Face ID, and sends the signed scan over the encrypted
link. It shows the station's answer: accepted, or refused with the reason.

## Files

Until the Xcode project exists, the sources are in `AppSources/`. SETUP.md moves them into the project.

| File | What it does |
|---|---|
| `QRRoundsGuardApp.swift` | The app: one window. |
| `GuardModel.swift` | Connects Core's `GuardController` (through `GuardEngine`) to the Keychain, the camera, the GPS and the screens. Asks for each permission when it is first needed. |
| `GuardEngine.swift` | Runs `GuardController` and the `NWConnection` to the station (Bonjour `_qrrounds._tcp`, peer-to-peer Wi-Fi) on one serial queue, so Face ID never freezes the screen. It only moves bytes: Core decides everything. |
| `GuardKeys.swift` | The guard's key in the Secure Enclave ("private key usage" + "biometry current set", this device only): Face ID for every signature, checked by the chip. In Debug Simulator builds only, a software key and a "Simulator: not secure" banner. |
| `KeychainGuardStore.swift` | The pairing, the scan counter and the consent, in the Keychain, "when unlocked, this device only". The app writes no files. |
| `LocationReader.swift` | One GPS reading per scan (`requestLocation()`), only after the consent screen and with iOS's "While Using the App". |
| `QRScannerView.swift` | The camera, reading one QR code. Only the code's text is used: no photo is saved. |
| `PrivacyInfo.xcprivacy` | The privacy manifest: what leaves the iPhone (name, position, scan records), only to the station, no tracking. |
| `Views/` | The screens: Pair this iPhone, the round, the consent screen (French, from `docs/privacy-gdpr.md`), Settings, the scan sheet, the startup problem screen. |
| `../Info.plist` | The permission texts, in one place (French, from `docs/privacy-gdpr.md`, section 8), and the Bonjour service. No "Always" location, no background mode. |

## How a scan goes

All in `GuardController` (Core), unit-tested in `Core/Tests/QRRoundsCoreTests/GuardControllerTests.swift`:

1. "Scan checkpoint" works only while connected, with the station's challenge, and one scan at a time.
2. The camera reads the code. The phone checks it with the station's key pinned at pairing: a fake, a
   code from another station, or a damaged code is refused **before** any GPS reading and before Face ID.
3. One GPS reading. At a checkpoint with a zone, no position means nothing is sent.
4. Face ID (the Secure Enclave signs). Cancelled or failed: nothing is sent, and the counter doesn't move.
5. The scan counter is saved in the Keychain, then the signed scan leaves. A counter is never used twice.
6. The station's answer is shown. If the connection ends before it, or the answer doesn't come within 10
   seconds, the guard is told the scan may not count and to scan again (the phone connects again).

Any connection error means a new connection with a new handshake (Face ID again): after 2, 4, 8, 16, then
every 30 seconds while the app is open. A connection stops at the first doubt: the station not found in
15 seconds, a handshake longer than 10 seconds, no answer to a scan in 10 seconds, or any message that
fails its checks. It doesn't retry on its own after a cancelled Face ID or after the
station refused the phone (revoked), so Face ID never pops up again and again.

The rules are in [docs/J2-architecture.md](../docs/J2-architecture.md), section "Guard app (phase 4)".
