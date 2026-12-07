# Station app: Xcode setup, click by click

The station's code was written without a Mac. **It has never been compiled.** The Swift files in
`AppSources/` are ready to drop into an Xcode project. This guide creates that project, then lists what
to check at the first build. Plan on about 30 minutes, plus fixing whatever the first build finds.

All security logic is in `Core/` and is unit-tested. The app files only draw screens and move bytes, so a
build error there is a SwiftUI or Apple-API detail, never a security check.

You need: a Mac with macOS 14 (Sonoma) or later, Xcode 15.3 or later (Xcode 16 or later is better), and an
Apple ID signed in to Xcode (Xcode › Settings… › Accounts › +).

## 1. Check the Core package first

In Terminal, at the repository root:

```sh
cd Core
swift test
```

Expected: `Executed 232 tests, with 0 failures`. These tests have only run on Linux so far, with
swift-crypto standing in for CryptoKit. This is the first run on Apple's CryptoKit. If one fails,
stop and report it before going on.

## 2. Create the project

1. Xcode › File › New › Project…
2. At the top, choose **macOS**. Choose **App**, then **Next**.
3. Fill in:
   - Product Name: `QRRoundsStation`
   - Team: your team (a free Apple ID shows as "Your Name (Personal Team)")
   - Organization Identifier: something unique to you, for example `com.yourname.qrrounds`
   - Interface: **SwiftUI**. Language: **Swift**.
   - Testing System: None. Storage: None. Leave "Host in CloudKit" unchecked.
4. **Next**. Choose the folder `Station-macOS` of this repository.
   **Uncheck "Create Git repository on my Mac"** (the repository already exists). Click **Create**.

You now have `Station-macOS/QRRoundsStation/QRRoundsStation.xcodeproj` and a source folder
`Station-macOS/QRRoundsStation/QRRoundsStation/`.

## 3. Put the app's files in the project

Quit Xcode (so it doesn't hold the template files), then in Terminal at the repository root:

```sh
cd Station-macOS
rm QRRoundsStation/QRRoundsStation/ContentView.swift QRRoundsStation/QRRoundsStation/QRRoundsStationApp.swift
git mv AppSources/*.swift QRRoundsStation/QRRoundsStation/
git mv AppSources/Views QRRoundsStation/QRRoundsStation/Views
```

Open `QRRoundsStation.xcodeproj` again. Xcode 16 and later show files added to the folder on their own.
If yours doesn't, or the files are grey: right-click the `QRRoundsStation` group › **Add Files to
"QRRoundsStation"…**, select the moved files and the `Views` folder, and check that target
`QRRoundsStation` is ticked. **Don't** tick "Copy items if needed".

Delete the empty `AppSources` folder.

## 4. Add the Core package

1. File › **Add Package Dependencies…**
2. Click **Add Local…** (bottom left), choose the repository's `Core` folder, then **Add Package**.
3. In "Choose Package Products", set `QRRoundsCore` to target **QRRoundsStation**, then **Add Package**.

Check: the project navigator shows `QRRoundsCore` under Package Dependencies. Under the target's General tab,
"Frameworks, Libraries, and Embedded Content" lists `QRRoundsCore`.

## 5. Target settings

Select the project (blue icon) › target **QRRoundsStation**.

**General:**
- Minimum Deployments: **macOS 14.0**. The code uses `MainActor.assumeIsolated` and macOS 14 SwiftUI.

**Signing & Capabilities:**
- Automatically manage signing: on. Team: yours.
- **App Sandbox** (already there): under Network, tick **Incoming Connections (Server)**. Under File Access,
  set **User Selected File** to **Read/Write** (for "Export PDF" and the guard data export). Leave
  everything else off: no outgoing connections, no camera, no location.
- Click **+ Capability**, add **Keychain Sharing**, and keep the group Xcode proposes. This is required,
  not optional. On macOS, the data protection keychain (where the keys are kept, "this device only") needs
  keychain access groups authorized by a provisioning profile (Apple TN3137). Without it, the station
  refuses to start with Keychain error -34018 instead of keeping its keys somewhere weaker.
  - If Xcode says your team can't use this capability (free account), note it in the pull request and use
    a team with a paid membership (the school's, if there is one). Don't remove `kSecUseDataProtectionKeychain`
    to make it work: that moves the keys to the old file-based keychain, which ignores "this device only".

**Info** (the target's Info tab, "Custom macOS Application Target Properties"). Add these two keys with
the **+** button:

| Key | Type | Value |
|---|---|---|
| Privacy - Local Network Usage Description (`NSLocalNetworkUsageDescription`) | String | `QR Rounds Station reçoit, chiffrés, les scans des iPhone des agents sur le réseau local.` |
| Bonjour services (`NSBonjourServices`) | Array | one item: `_qrrounds._tcp` |

Listening for connections needs no permission, but advertising a Bonjour service does (Apple TN3179). macOS
asks once, the first time the station advertises.

**Build Settings** (search box at the top right):
- `Swift Language Version`: **Swift 5**. The code is written for Swift 6 checks but has never been
  compiled; Swift 5 mode turns concurrency problems into warnings for the first build.
- `Default Actor Isolation` (only in Xcode 26 and later): **nonisolated**. New Xcode 26 projects default
  to MainActor. This code marks its main-actor types itself, and `ExportedFile` (a `FileDocument`) must
  not be main-actor.

## 6. First build: checklist

Press ⌘B. Then go through this list. Each item is something written without a compiler, most likely
first.

- [ ] `QRRoundsStationApp.swift`: the app has one `Window` scene. Closing the window quits the app.
- [ ] `Notifier.swift`: `userNotificationCenter(_:willPresent:)` is the `async` form. If Xcode complains
      about the delegate method, use the completion-handler form instead.
- [ ] `StationServer.swift`: `MainActor.assumeIsolated` in the `NWListener` and `NWConnection` handlers.
      They run on the main queue (`start(queue: .main)`), so this is correct. If Swift 6 mode complains
      about `Sendable`, keep Swift 5 mode for now and write the warning in the pull request.
- [ ] `CheckpointsPDF.swift`: `ImageRenderer.render` into a `CGContext` PDF. Open the exported PDF in
      Preview: one A4 page per checkpoint, sharp QR code, name and ID readable.
- [ ] `Views/*.swift`: `ContentUnavailableView` and `onChange(of:) { }` with no parameters need macOS 14.
- [ ] Texts with a timer (`Text(date, style: .timer)` inside another text) show a countdown, not
      `Text(...)`. They are single string literals on purpose: written as `"a" + "b"`, they would print the
      struct.
- [ ] No warnings about `print`, force unwraps, `try!`: there are none, keep it that way.

Frameworks used: SwiftUI, Foundation, CryptoKit, Security, Network, UserNotifications, CoreImage, os, and
QRRoundsCore. Two more are outside the plan's list and are flagged in the pull request:
**UniformTypeIdentifiers** (the file types for the save panel) and **Core Graphics** (the PDF context;
it comes in through SwiftUI and CoreImage, with no import of its own).

## 7. First run

1. ⌘R. macOS may ask to allow notifications (allow) and local network access (allow).
2. The window opens on **Round**. Go to **Station**: the key fingerprint shows (8 groups of 4 hex
   digits). The network status says "Listening: Bonjour service _qrrounds._tcp…".
3. Check from Terminal that the station is advertised:

   ```sh
   dns-sd -B _qrrounds._tcp
   ```

   Expected: one line with `QR Rounds XXXX` (the first 4 hex digits of the fingerprint). Ctrl-C to stop.
4. Quit and run again: same fingerprint, same name (the keys were kept in the Keychain).

Then run the tests in [MANUAL-TESTS.md](MANUAL-TESTS.md).

## Troubleshooting

| What you see | Why | What to do |
|---|---|---|
| "Keychain error -34018 (missing entitlement)" | No keychain access group (step 5) | Add the Keychain Sharing capability; check the target's Team; clean (⇧⌘K) and build again |
| "The station's keys are missing from the Keychain, but a backup file exists" | The keys were deleted (or the app's bundle ID or team changed, so it sees another keychain group) | Change the bundle ID and team back. If the keys are really gone, "Start a new, empty station" keeps the old file aside: every phone must pair again |
| "The station's backup file is missing, but its keys are in the Keychain" | `station.qrrbackup` was deleted or moved | Put it back in `~/Library/Containers/<bundle ID>/Data/Library/Application Support/QRRounds/`, or start a new, empty station (same keys; phones pair again) |
| "The backup could not be decrypted…" or another backup error | The file was changed, damaged, or encrypted with another key | Nothing was overwritten. Keep the file for the report. "Start a new, empty station" renames it `station-unreadable-<time>.qrrbackup` and starts empty |
| `dns-sd -B` shows nothing | Local network access refused, or the Bonjour key is missing | System Settings › Privacy & Security › Local Network: allow QRRoundsStation. Check `NSBonjourServices` |
| The phone doesn't find the station | Different networks, or the Wi-Fi blocks devices from talking to each other | Peer-to-peer Wi-Fi is on (`includePeerToPeer`): keep Wi-Fi turned on on both, even with no shared network |
| The status says "The listener stopped" | Network error | Quit and open the app again; the reason is in the status |

To start completely from scratch on a test Mac (this deletes the station's keys and its log):

```sh
security delete-generic-password -s QRRoundsStation -a station-signing-key
security delete-generic-password -s QRRoundsStation -a backup-key
```

The `security` tool reads the file-based keychain, so it may say the item isn't found. If it does, open
Keychain Access, search for `QRRoundsStation`, and delete both items. Then delete the backup folder above.
