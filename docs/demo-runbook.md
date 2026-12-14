# J5: demo runbook

The demo shows one thing: **a guard can only prove a visit by really being at the checkpoint.** First a
normal round, then attacks that must be refused. Target length: about 10 minutes.

What's needed:

- The Mac with the station app (`QRRoundsStation`), plugged in, on a projector.
- A real iPhone with Face ID and the guard app (`QRRoundsGuard`), and a cable to show its screen.
- Printed checkpoint codes (below), and a second set made by another station (the fakes).

Every name and position in the demo is made up: guard "Alex Martin", checkpoints "Main entrance",
"Hall A" and "Server room". Don't write the demo room's real position in the repository or in a screenshot.

Words in **bold** are the exact labels on screen. Sentences in quotes are the exact text the apps show.

## Before the demo

### The day before

- [ ] **Reinstall the guard app from Xcode** (`QRRoundsGuard`, the iPhone as destination, ⌘R). With a free
      Apple account the app stops opening 7 days after it was installed (slide 4). Running it again over
      the old one keeps its key and pairing ([Guard-iOS/SETUP.md](../Guard-iOS/SETUP.md), section 8).
- [ ] **Developer Mode** is on (Settings › Privacy & Security › Developer Mode) and the developer is trusted
      (Settings › General › VPN & Device Management › Trust).
- [ ] **Face ID is set up** on the iPhone, with the face of the person who scans. Don't change Face ID or add
      an alternate appearance after pairing: the key stops working for good, and the phone must pair again.
- [ ] **Both clocks set automatically.** The handshake refuses a clock more than 2 minutes off: "Refused: a
      message's time is more than 2 minutes away from this device's clock."
- [ ] **The fake codes.** On a second Mac, run the station and add a checkpoint "Hall A", then **Export the
      codes as a PDF** and print it. With only one Mac: do it first, then delete the station's two Keychain
      items and its backup folder ([Station-macOS/SETUP.md](../Station-macOS/SETUP.md), end of
      Troubleshooting), and only then set up the real demo station.
- [ ] **The real checkpoints**, on the demo station's **Checkpoints** screen (**Add a checkpoint**), as in
      the table below. Then **Export the codes as a PDF** and print it. Write "FAKE" on the back of the
      fake set only.

| Checkpoint | Zone | Used for |
|---|---|---|
| Main entrance | none | the normal round |
| Hall A | **Check the phone's position at this checkpoint**: the demo room's position, read in a map app; radius 150 m (GPS is poor indoors) | the normal round, with a zone |
| Server room | a made-up point a few km away (for example `45.0000` / `5.0000`), radius 30 m | the "outside its zone" attack |

- [ ] **Rehearse the whole script once**, in the demo room if possible. The first scan shows the consent
      screen and the iOS prompts (camera, local network, Face ID, location "While Using the App"): answer
      them during the rehearsal, so the demo has no surprise.
- [ ] **Test the network plan B**: turn on the iPhone's Personal Hotspot, join it from the Mac, and check that
      the phone finds the station. Peer-to-peer Wi-Fi also works with no shared network, as long as Wi-Fi is
      on on both. School Wi-Fi often blocks devices from talking to each other: that's what plan B is for.
- [ ] Run `cd Core && swift test` once on the demo Mac (257 tests, 0 failures), so the filtered runs in
      part B start fast.

### One hour before

- [ ] iPhone charged above 80 %, the Mac plugged in, both chargers and the cable in the room.
- [ ] Local network allowed on both: Mac, System Settings › Privacy & Security › Local Network ›
      QRRoundsStation; iPhone, Settings › Privacy & Security › Local Network › QR Rounds.
- [ ] Notifications allowed for the station, and Focus off on the Mac, so "Scan refused" shows.
- [ ] Run the station in **Release** (Product › Scheme › Edit Scheme… › Run › Build Configuration). The
      Debug build shows each code's text under its QR code, a helper for the iPhone Simulator only. Keep a
      Debug build and the Simulator as the last resort if the iPhone fails ([README](../README.md),
      "Running both apps in Xcode").
- [ ] Show the iPhone's screen: QuickTime Player › File › New Movie Recording, then choose the iPhone in the
      menu next to the record button (with the cable). Check it on the projector.
- [ ] On the iPhone: location for QR Rounds is "While Using the App" with Precise Location on; camera on.

### Five minutes before

- [ ] Both apps open. The station's **Round** screen shows no running round. Close every other app.
- [ ] Do Not Disturb on the iPhone, so no personal message appears on the projector.
- [ ] The printed codes in order on the table: real set, then the fake set and the "Server room" code.
- [ ] A Terminal window on the Mac, in `Core/`, for part B.

## The demo script

The "Who" column stays empty until the team decides (see [Who presents what](#who-presents-what)).

### Part A: a normal round (about 5 minutes)

| Step | Who | What to do | What the audience should see | Why it matters |
|---|---|---|---|---|
| A1 | | On the station, open **Pair a phone**. On the iPhone, type "Alex Martin" and tap **Scan the station's pairing code**, then point it at the screen | Both screens show the same 6-digit **Comparison code**; the station shows the name | Pairing with a QR code and a fingerprint comparison: no man-in-the-middle at the first contact (slide 17) |
| A2 | | Compare the digits aloud, then click **Approve**. Face ID on the iPhone | The phone says **Connected**. **Guards** shows Alex Martin with a green dot and a fingerprint; the phone's Settings shows the same one | The station only trusts the key it registered; the guard signs each connection after Face ID (slide 18) |
| A3 | | On **Round**, choose "Main entrance" and "Hall A", set a time limit, click **Start the round** | "Round 1 is running", "0 of 2 checkpoints visited." | Supervision on the Mac (slide 5) |
| A4 | | On the iPhone, **Scan checkpoint**, scan "Main entrance" | "Main entrance: reading the position, then Face ID, then the station's answer…", Face ID, then **Accepted**: "Accepted: Main entrance." | Face ID asked for this one signature; the Secure Enclave key signs the scan (slide 16) |
| A5 | | Scan "Hall A" (the zone around the room) | **Accepted**. The station shows "Round 1 was completed: every checkpoint was visited in time." | The position is inside the zone, checked by the station |
| A6 | | On **Log**, select the "Hall A" line, then **Check this scan's evidence** | "The evidence is valid: signed by the guard's phone, for Hall A…" | The station keeps the signed bytes: anyone can check them again later (repudiation) |

### Part B: attacks that must be refused (about 5 minutes)

| Step | Who | What to do | What the audience should see | Why it matters |
|---|---|---|---|---|
| B1 | | Scan the **fake "Hall A"** code, made by another station | **Not sent**: "This checkpoint code is not signed by your station: it may be a fake. Nothing was sent." No Face ID, no location arrow, nothing on the station | Spoofing: the phone checks the station's signature first, before GPS and Face ID |
| B2 | | Scan any other QR code (a web address on a poster or a product) | **Not sent**: "This QR code is not a QR Rounds checkpoint. Nothing was sent." Nothing opens | Validate every input before using it |
| B3 | | Scan the **"Server room"** code (its zone is a few km away) | Face ID, then **Refused**: "Refused: the phone was N m from the checkpoint, and its zone allows M m." A red line in **Log**, an entry in **Alerts**, and a notification "Scan refused" with no name in it | A photo of a code scanned somewhere else is refused by the station; lock-screen notifications say nothing personal (slide 19) |
| B4 | | **Replay.** Say it: the app can't send a recorded scan again, and on the Wi-Fi every message is encrypted and numbered. Show the tests that do it, in Terminal: `swift test --filter 'Replay\|SameScanTwice\|CounterNotIncreasing\|ChallengeCannotBeReused'` | The test names scroll by, then "0 failures" | Anti-replay: timestamp, nonce, counter, one-time challenge (slide 17). Tests: `testSameScanTwiceIsRejected`, `testCounterNotIncreasingIsRejected`, `testChallengeCannotBeReused` (ScanVerifierTests), `testReplayedFrameIsRefused` (SecureLinkTests), `testReplayedMessageIsRefused` (SecureChannelTests) |
| B5 | | **Modified message.** Same: a message changed on the network can't be shown live with the app. Run `swift test --filter 'Modified\|ChangedAfterSigning'` | "0 failures" | AES-GCM and signatures refuse any changed byte. Tests: `testModifiedFrameIsRefused` (SecureLinkTests), `testModifiedMessageIsRefused` (SecureChannelTests), `testReportChangedAfterSigningIsRejected` (ScanVerifierTests) |
| B6 | | **Fake Mac.** On the second Mac, open its station: its **Station** screen shows another fingerprint and another name ("QR Rounds" + other digits). Quit the real station | The phone never connects to the second Mac: **Not connected**, "The station was not found on the network…", and it tries again later. Open the real station again: it reconnects | The phone only talks to the station whose name and key it pinned at pairing |
| B7 | | Then show the case the app can't stage: a fake Mac using the **same** name. `swift test --filter 'FakeStation\|SwappedEphemeralKeys'` | "0 failures" | In the test, the phone shows "Refused: the station's signature is wrong. This may be a fake Mac or a man-in-the-middle." and asks for no Face ID. Tests: `testFakeStationIsRefused` (GuardControllerTests and SecureLinkTests), `testFakeStationDuringPairingIsRefused`, `testSwappedEphemeralKeysAreRefused` |

If there is time, also show these live:

| Step | What to do | What the audience should see | Why it matters |
|---|---|---|---|
| B8 | Scan "Main entrance" and **Cancel** Face ID | **Not sent**: "Cancelled: the guard did not confirm (Face ID), so nothing was sent." No new line on the station | No Face ID, no signature: there is no `if` in the app to patch out |
| B9 | On the station, **New QR code…** for "Main entrance", then scan the old printed code | **Refused**: "Refused: this QR code was replaced by a newer one (an old printed or photographed code)." | Old or photographed codes stop working at once |
| B10 | Scan, and turn on Airplane Mode right after Face ID | Within about 10 seconds: **No answer**, "The connection ended before the station answered: this scan may not count…". Turn it off: the phone reconnects | Fail secure: the phone never claims a scan counted when it doesn't know |

Phase 6 of the build plan (the attack lab) may later add a tool that replays and changes real messages
live. Until then, steps B4, B5 and B7 show the unit tests, and say so.

## If something goes wrong

| What you see | What to do |
|---|---|
| "The station was not found on the network…" | Plan B: the iPhone's Personal Hotspot, with the Mac joined to it. Or Wi-Fi on on both with no network (peer-to-peer) |
| The app doesn't open on the iPhone | The 7 days are over: connect the cable, ⌘R from Xcode |
| "This iPhone's key can't be used any more", or Face ID always "Cancelled" while looking at the phone | Face ID was changed since pairing: Settings › **Unpair this iPhone**, **Revoke the phone…** on the station, pair again (step A1) |
| "Camera access is off for QR Rounds…", or "Location is off for QR Rounds…" | Settings › QR Rounds: Camera on, Location "While Using the App" |
| **Not connected** with "Next try at …" | Wait for the next try, or tap **Connect now** (Face ID) |
| "The station closed the connection after checking this phone…" | The phone was revoked or never approved: unpair and pair again |
| A refused handshake about the clock | Set the date and time automatically on both, then **Connect now** |
| The iPhone fails completely | Last resort: Debug builds of both apps and the iPhone Simulator, pasting the codes' text (Guard-iOS/SETUP.md, section 7). Say that the Simulator has no Face ID and no Secure Enclave |

## Who presents what

| Part | What it covers | Name |
|---|---|---|
| Introduction | The goal, the two apps, the threat model in one sentence (J1) | |
| Station (supervisor) | Steps A1 to A3 and A6 on the Mac, then the station's side of part B | |
| Guard (iPhone) | Steps A1, A4, A5 and B1 to B3 on the phone | |
| Attacks in the tests | Steps B4, B5 and B7 in Terminal, and what each test proves | |
| Fake Mac | Step B6 with the second Mac | |
| Backup | Watches the time, holds the plan B, takes over if a device fails | |

## After the demo

- On the iPhone: Settings › **Unpair this iPhone** › **Unpair**. On the station: **Guards** › **Revoke the
  phone…**.
- The demo's names and positions are made up. Don't commit screenshots that show the demo room's position.
- Throw away the printed fake codes.
