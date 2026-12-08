# Station app: open the included Xcode project

The project is included in Git. Its sources are in
`QRRoundsStation/QRRoundsStation/`; keep that layout when cloning or pulling.
The Mac app and iPhone Simulator completed a pairing, accepted a checkpoint scan,
and completed a round on 9 December 2026. The full manual test suite remains to be run.

## 1. Prerequisites and Core tests

Use a Mac with macOS 14 or later and a full Xcode installation with its first-launch
setup and license completed. From the repository root:

```sh
cd Core
swift test
cd ..
```

Expected: 257 tests, zero failures.

## 2. Open the shared workspace

Close standalone project windows, then run from the repository root:

```sh
open IOSsecurity.xcworkspace
```

This opens both included projects with their local `Core` dependency in one workspace.
Opening the same package in two separate project windows can produce
"Couldn't load Core because it is already opened from another project or workspace".
The relative package references work anywhere the repository is cloned.

## 3. Select the scheme

Choose `QRRoundsStation` and destination `My Mac` in the toolbar.
Both application schemes are shared in Git.

## 4. Set your signing team

Select the blue QRRoundsStation project icon, then target QRRoundsStation and
Signing & Capabilities. Enable Automatically manage signing and select your own Team;
connect your Apple Account in Xcode Settings > Accounts if necessary.
The project currently contains the development team used for the first successful run;
other developers must select a team they belong to. Team identifiers are not credentials.

Keep Keychain Sharing and its access group. If your team cannot provision this capability,
use a team that can and report the signing error. The app deliberately refuses to weaken
its Keychain storage to work around missing entitlements.

## 5. Included target settings

The project already sets macOS 14, Swift 5 mode and nonisolated default actor isolation.
App Sandbox allows incoming connections and user-selected files in read/write mode.
The permission text and `_qrrounds._tcp` Bonjour service are included in the project.
No source moves, new Xcode project or manual package addition is required.

Press Command-B to build, then Command-R to launch. Allow local network access and
notifications when asked. After testing, switch schemes in the same workspace to run
the Guard app while keeping the Station open.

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
