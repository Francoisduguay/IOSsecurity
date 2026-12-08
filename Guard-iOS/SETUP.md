# Guard app: open the included Xcode project

The project is included in Git. Its sources and privacy manifest are in
`QRRoundsGuard/QRRoundsGuard/`. `Info.plist` remains in `Guard-iOS/` and is already
referenced by the target.

## 1. Prerequisites and Core tests

Use a Mac with a full Xcode installation and an installed iOS Simulator runtime.
For physical-device testing, use an iPhone with Face ID on iOS 16 or later and an
Apple Account configured in Xcode. From the repository root:

```sh
cd Core
swift test
cd ..
```

Expected: 257 tests, zero failures. Set up and run the Station first using
[Station-macOS/SETUP.md](../Station-macOS/SETUP.md).

## 2. Open the shared workspace

Close standalone project windows, then run from the repository root:

```sh
open IOSsecurity.xcworkspace
```

Both apps share the local Core package inside this workspace. Keep this checkout's
folder layout and select schemes in the same window.

## 3. Select a simulator

Choose scheme `QRRoundsGuard` and a named iPhone Simulator in the toolbar.
If no simulator is available, install an iOS runtime in Xcode's component settings.
The app scheme is shared in Git. No new project, source moves or package addition is needed.

## 4. Set your signing team for a physical iPhone

Select the blue QRRoundsGuard project icon, then target QRRoundsGuard and
Signing & Capabilities. Keep Automatically manage signing enabled and select your
own Team before installing on a physical iPhone. The team saved for the first run
must be replaced with a team you belong to. No extra Keychain or network capability
is needed on iOS. Keep Background Modes disabled.

## 5. Included target settings

The target already sets iOS 16, Swift 5 mode and nonisolated default actor isolation.
`Info.plist File` is `$(SRCROOT)/../Info.plist`, with Generate Info.plist File enabled.
Camera, location, Face ID, local-network permission texts and `_qrrounds._tcp` are
included, along with the privacy manifest.

The Simulator Debug app paired with the Station, sent an accepted checkpoint scan,
and completed a round on 9 December 2026. Camera capture, Face ID and Secure Enclave
behavior still need a physical iPhone; the complete manual test suite is not yet signed off.

## 6. First build: checklist

Choose an iPhone Simulator at the top, then ⌘B. Go through this list: each item is something written
without a compiler, most likely first.

- [ ] `GuardKeys.swift`: `SecureEnclave.P256.Signing.PrivateKey(accessControl:)` and
      `init(dataRepresentation:authenticationContext:)` (checked in Apple's documentation, not built).
      `LAContext.localizedReason`: if Xcode doesn't know it, delete that line (Face ID shows no reason
      text anyway).
- [ ] `LocationReader.swift` and `QRScannerView.swift`: delegate methods marked `nonisolated`, which hop
      back with `Task { @MainActor in … }`. If Swift complains, keep Swift 5 mode and write the warning in
      the pull request.
- [ ] `GuardEngine.swift`: `NWEndpoint.service(name:type:domain:interface:)`, and `case let .dns(code)` on
      `NWError` (the local network refusal, -65570).
- [ ] `Views/*.swift`: `NavigationStack`, `LabeledContent` and `TextField(…, axis:)` need iOS 16;
      `onChange(of:) { newValue in … }` is the iOS 16 form (a deprecation warning on newer SDKs is fine).
- [ ] `ConsentView.swift`: the bold words show in bold, not with `**` around them. Each paragraph is a
      single string literal on purpose.
- [ ] No warnings about `print`, force unwraps, `try!`: there are none, keep it that way.

Frameworks used: SwiftUI, Foundation, CryptoKit, Security, LocalAuthentication, Network, AVFoundation,
CoreLocation, os, and QRRoundsCore. One more is outside the plan's list and is flagged in the pull
request: **UIKit**, for the camera preview (`UIViewControllerRepresentable`, `AVCaptureVideoPreviewLayer`).

## 7. First run, in the Simulator (Debug)

The Simulator has no camera and no Secure Enclave. In Debug builds only, the app uses a software key and
shows a red **"Simulator: not secure"** banner, and the scan sheet has a field to paste a code's text. The
station (Debug build, on the same Mac) shows each code's text under its QR code: select it, copy it (⌘C),
and paste it in the Simulator (the Simulator shares the Mac's clipboard).

1. Run the station (Debug). Open **Pair a phone**.
2. ⌘R the guard app on an iPhone Simulator: the banner shows, then "Pair this iPhone".
3. Type a made-up name ("Guard One"), tap **Scan the station's pairing code**, paste the pairing code's
   text, **Use this code**. Both screens show the same 6 digits. Approve on the station.
4. Run part A of [MANUAL-TESTS.md](MANUAL-TESTS.md).

A Release build refuses to start in the Simulator (no Secure Enclave): that is on purpose.

## 8. Install on your iPhone (free Apple ID)

1. Connect the iPhone with its cable, unlock it, and tap **Trust** if it asks.
2. At the top of Xcode, choose your iPhone as the run destination. ⌘R.
3. **Developer Mode** (iOS 16 and later): the first time, the iPhone refuses to run the app. On the iPhone:
   Settings › Privacy & Security › **Developer Mode** › on. The iPhone restarts; after unlocking, confirm
   **Turn On**. Then ⌘R again in Xcode.
4. **Trust the developer**: the first launch says "Untrusted Developer". On the iPhone: Settings › General ›
   **VPN & Device Management** › your Apple ID under "Developer App" › **Trust**. Open the app again.
5. **The app expires after 7 days** with a free Apple ID: it stops opening. Connect the iPhone and ⌘R
   again from Xcode. Its Keychain items (key, pairing, counter) stay when you run it again over the old
   one. Don't delete the app to start again: iOS may keep its Keychain items anyway (Apple doesn't promise
   either way). Use the app's Settings › **Unpair this iPhone**, and revoke the phone on the station.

Face ID must be set up on the iPhone (Settings › Face ID & Passcode) before the first launch: the app makes
its key at first launch, and a key that needs Face ID can't be made without it.

Then run part B of [MANUAL-TESTS.md](MANUAL-TESTS.md).

## Troubleshooting

| What you see | Why | What to do |
|---|---|---|
| "Set up Face ID first" at launch | No face enrolled | Settings › Face ID & Passcode, then **Try again** |
| "Face ID is off for QR Rounds" | The Face ID permission was refused | Settings › QR Rounds › Face ID: on, then **Try again** |
| "This iPhone has no Secure Enclave" | Very old device | Use another iPhone: the app won't run without a Secure Enclave (fail secure) |
| "Release builds don't run in the Simulator" | Release configuration in the Simulator | Use the Debug configuration (the default for ⌘R) |
| "This iPhone's key can't be used any more" at launch, or connecting always ends with "Cancelled: the guard did not confirm (Face ID)" while you look at the iPhone | Face ID was set up again since pairing: the key ("biometry current set") stopped working for good. Or the app was restored from a backup | **Unpair this iPhone** (start-up screen or Settings), revoke it on the station, pair again |
| "Local network access is off for QR Rounds" | The local network permission was refused | Settings › Privacy & Security › Local Network › QR Rounds: on |
| "The station was not found on the network" | Station app closed, or Wi-Fi off on one side | Open the station; turn Wi-Fi on on both (peer-to-peer works even without a shared network) |
| "The station closed the connection after checking this phone" | The phone was revoked (or never approved) | Ask the supervisor; unpair and pair again if it was revoked |
| The app doesn't open any more | Free Apple ID: 7 days have passed | Connect the iPhone, ⌘R from Xcode |
