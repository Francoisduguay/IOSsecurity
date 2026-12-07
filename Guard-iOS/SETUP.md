# Guard app: Xcode setup, click by click

The guard app's code was written without a Mac. **It has never been compiled.** The Swift files in
`AppSources/` are ready to drop into an Xcode project. This guide creates that project, then installs the
app on an iPhone with a free Apple ID. Plan on about 45 minutes, plus fixing whatever the first build
finds.

All security logic is in `Core/` and is unit-tested. The app files only draw screens and connect Core to
the camera, the GPS, the Keychain, Face ID and the network, so a build error there is a SwiftUI or
Apple-API detail, never a security check.

You need: a Mac with Xcode 15.3 or later (Xcode 16 or later is better), an Apple ID signed in to Xcode
(Xcode › Settings… › Accounts › +), an iPhone with Face ID on iOS 16 or later, and its USB cable. Set up
the station first ([Station-macOS/SETUP.md](../Station-macOS/SETUP.md)): the phone has nothing to talk to
without it.

## 1. Check the Core package first

In Terminal, at the repository root:

```sh
cd Core
swift test
```

Expected: `Executed 257 tests, with 0 failures`. If one fails, stop and report it before going on.

## 2. Create the project

1. Xcode › File › New › Project…
2. At the top, choose **iOS**. Choose **App**, then **Next**.
3. Fill in:
   - Product Name: `QRRoundsGuard`
   - Team: your team (a free Apple ID shows as "Your Name (Personal Team)")
   - Organization Identifier: something unique to you, for example `com.yourname.qrrounds`
   - Interface: **SwiftUI**. Language: **Swift**.
   - Testing System: None. Storage: None. Leave "Host in CloudKit" unchecked.
4. **Next**. Choose the folder `Guard-iOS` of this repository.
   **Uncheck "Create Git repository on my Mac"** (the repository already exists). Click **Create**.

You now have `Guard-iOS/QRRoundsGuard/QRRoundsGuard.xcodeproj` and a source folder
`Guard-iOS/QRRoundsGuard/QRRoundsGuard/`.

## 3. Put the app's files in the project

Quit Xcode (so it doesn't hold the template files), then in Terminal at the repository root:

```sh
cd Guard-iOS
rm QRRoundsGuard/QRRoundsGuard/ContentView.swift QRRoundsGuard/QRRoundsGuard/QRRoundsGuardApp.swift
git mv AppSources/*.swift AppSources/PrivacyInfo.xcprivacy QRRoundsGuard/QRRoundsGuard/
git mv AppSources/Views QRRoundsGuard/QRRoundsGuard/Views
```

`Guard-iOS/Info.plist` stays where it is (step 5 points the target to it).

Open `QRRoundsGuard.xcodeproj` again. Xcode 16 and later show files added to the folder on their own.
If yours doesn't, or the files are grey: right-click the `QRRoundsGuard` group › **Add Files to
"QRRoundsGuard"…**, select the moved files, `PrivacyInfo.xcprivacy` and the `Views` folder, and check that
target `QRRoundsGuard` is ticked. **Don't** tick "Copy items if needed".

Delete the empty `AppSources` folder.

## 4. Add the Core package

1. File › **Add Package Dependencies…**
2. Click **Add Local…** (bottom left), choose the repository's `Core` folder, then **Add Package**.
3. In "Choose Package Products", set `QRRoundsCore` to target **QRRoundsGuard**, then **Add Package**.

Check: the project navigator shows `QRRoundsCore` under Package Dependencies. Under the target's General tab,
"Frameworks, Libraries, and Embedded Content" lists `QRRoundsCore`.

## 5. Target settings

Select the project (blue icon) › target **QRRoundsGuard**.

**General:**
- Supported Destinations: keep **iPhone** only (remove iPad, Mac and Vision if they are listed).
- Minimum Deployments: **iOS 16.0**.

**Signing & Capabilities:**
- Automatically manage signing: on. Team: yours.
- Add **no** capability for the Keychain, the Secure Enclave or the network: none is needed on iOS.
- **Don't add Background Modes.** The app must not run in the background (docs/privacy-gdpr.md).
- Optional: **+ Capability › Data Protection**, "Complete Protection". The app writes no files of its own
  (everything is in the Keychain), so this only protects what iOS writes for it. If your team can't add
  it (free account), skip it and say so in the pull request.

**Build Settings** (search box at the top right):
- `Info.plist File` (`INFOPLIST_FILE`): **`$(SRCROOT)/../Info.plist`**. Keep `Generate Info.plist File` on
  **Yes**: Xcode merges the generated keys with this file. The file holds the four permission texts and
  the Bonjour service, in one place (French, word for word from docs/privacy-gdpr.md, section 8), and the
  name under the icon, "QR Rounds". Leave the General tab's "Display Name" empty.
- `Swift Language Version`: **Swift 5**. The code is written for Swift 6 checks but has never been
  compiled; Swift 5 mode turns concurrency problems into warnings for the first build.
- `Default Actor Isolation` (only in Xcode 26 and later): **nonisolated**. New Xcode 26 projects default
  to MainActor. This code marks its main-actor types itself, and `GuardEngine` must not be main-actor.

After the first build, the target's **Info** tab must show: Bundle display name (`QR Rounds`), Privacy -
Camera Usage Description, Privacy - Location When In Use Usage Description, Privacy - Face ID Usage
Description, Privacy - Local Network Usage Description, and Bonjour services (`_qrrounds._tcp`). It must
**not** show "Location Always" or "Required background modes". If the six keys are missing, add them by
hand from `Guard-iOS/Info.plist` and tell us in the pull request.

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
