# QR Rounds Station (Mac app)

> **Status:** built and launched on macOS, with a successful Simulator pairing and round.
> Open `../IOSsecurity.xcworkspace` and follow [SETUP.md](SETUP.md), then run
> [MANUAL-TESTS.md](MANUAL-TESTS.md). Core has 257 passing unit tests on macOS.

The supervisor's Mac: it signs the checkpoint QR codes, pairs the guards' iPhones, receives and checks
every scan over the encrypted link, runs the rounds, raises alerts, and keeps the round log in an
encrypted backup.

## Files

The project is included. Sources listed below are in `QRRoundsStation/QRRoundsStation/`.

| File | What it does |
|---|---|
| `QRRoundsStationApp.swift` | The app: one window. |
| `StationModel.swift` | Connects Core's `StationController` to the Keychain, the backup file, the network, notifications and the screens. Starts the station, or says why it can't. |
| `KeychainStore.swift` | The station's two keys (signing key P-256, backup key AES-256) in the data protection keychain, "when unlocked, this device only". New keys only on the very first launch. |
| `StationServer.swift` | `NWListener` with Bonjour `_qrrounds._tcp` and peer-to-peer Wi-Fi; one `NWConnection` per phone. It only moves bytes: Core decides everything. |
| `Notifier.swift` | macOS notifications for alerts, with generic text (no names, codes or positions). |
| `QRCodeImage.swift` | QR codes drawn by CoreImage. |
| `CheckpointsPDF.swift` | The checkpoint codes as an A4 PDF to print, and the file type used to save exports. |
| `Views/` | The screens: Round, Log, Alerts, Checkpoints, Pair a phone, Guards, Station, and the startup problem screen. |

## How the station decides

Every network event and every click goes to `StationController` (Core). It returns the bytes to send and
the connections to close, and updates the log, the round and the alerts. The app does exactly that, in
that order. The rules are in [docs/J2-architecture.md](../docs/J2-architecture.md), section "Station app
(phase 3)", and they are unit-tested in `Core/Tests/QRRoundsCoreTests/StationControllerTests.swift`.
