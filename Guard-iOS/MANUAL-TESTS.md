# Guard app: manual tests

Run these after [SETUP.md](SETUP.md), with the station running (Debug build, on a Mac). Part A runs in the
iPhone Simulator; part B needs a real iPhone with Face ID. Write the date, the iOS, macOS and Xcode
versions, and every result (pass, or what happened) in the pull request.

Use made-up names only ("Main entrance", "Garage", "Guard One"). When a test needs a real position (the
zone tests at a test site), don't write that position in the repository, the pull request or a
screenshot. Part B of [Station-macOS/MANUAL-TESTS.md](../Station-macOS/MANUAL-TESTS.md) runs with the same
setup: do both together.

## A. Simulator (Debug build)

### A1. Start and pairing
1. Launch: the red **"Simulator: not secure"** banner is at the top, then "Pair this iPhone" with the
   key's fingerprint at the bottom.
2. With the name field empty, the scan button is greyed out. Type `   ` (spaces only): still greyed out.
3. Type "Guard One", tap **Scan the station's pairing code**, paste `hello`: "This is not a QR Rounds
   pairing code." Nothing else happens on the station.
4. Paste the station's pairing code text: "Connecting…", then the 6-digit code, the same as on the
   station, with the name "Guard One". **Approve** on the station: the round screen says **Connected**.
5. Settings (gear): the guard's fingerprint is the one the station shows in **Guards**; the station's
   fingerprint is the one in **Station**.

### A2. Scans (no position in the Simulator unless you set one: Features › Location)
1. Tap **Scan checkpoint**: the consent screen comes first, in French, with the bold words in bold.
   **Pas maintenant**: the paste sheet opens. Paste "Main entrance"'s code (no zone): "Accepted: Main
   entrance. The phone had no GPS position for this scan."
2. Paste "Garage"'s code (with a zone): the consent screen comes back. **Pas maintenant** again: "Garage
   checks your position, and the phone has none… Nothing was sent." The station's log has no new line.
3. Paste a code from a **second station** (another Debug station, or one made before "Start a new
   station"): "This checkpoint code is not signed by your station: it may be a fake. Nothing was sent." No
   consent screen, no position read, nothing on the station.
4. Paste a checkpoint code with one letter changed in the middle: the same "not signed" refusal.
5. On the station, **New QR code…** for "Main entrance", then paste its old code: refused by the station
   with the reason; a red line in the station's log. Paste the new code: accepted.
6. Settings › **Votre position pendant les rondes**: the same French text. Settings shows "Scans signed"
   going up by one for each scan that left (accepted or refused by the station), not for refusals made on
   the phone.

### A3. Connections
1. Quit the station: the phone says **Not connected**, "Next try at …", and the tries come after 2, 4, 8,
   16, then every 30 seconds (watch the times).
2. Open the station again: the phone connects at the next try (the log says "phone connected").
3. On the station, **Revoke the phone…**: the phone tries once more, then stays on "The station closed the
   connection after checking this phone: the supervisor may have revoked it." and stops trying.
4. Settings › **Unpair this iPhone** › Unpair: back to "Pair this iPhone", with a **new** fingerprint.
   Pair again (the station shows a new guard).
5. Open the app switcher (drag up from the bottom edge of the screen and hold, as on an iPhone): the app's
   card shows the QR Rounds cover, not the round screen.

## B. On the iPhone

### B1. Install and first launch
1. Install with a free Apple ID (SETUP.md, section 8): Developer Mode, Trust, and note the date: the app
   stops opening after 7 days.
2. First launch: **no** banner, no permission prompt yet. The fingerprint shows.
3. The icon's name is **QR Rounds**. Pair as in A1, scanning the code with the camera: iOS asks for the
   **camera** now (with the French text from the privacy doc), then for the **local network**, then whether
   "QR Rounds" may use **Face ID**, then Face ID itself. Approve on the station: **Connected**.

### B2. Face ID can't be skipped
1. Tap **Scan checkpoint**, scan "Main entrance", and when Face ID shows, look away until it fails, then
   **Cancel**: "Cancelled: the guard did not confirm (Face ID), so nothing was sent." The station's log
   has no new line. Settings: "Scans signed" didn't change.
2. Scan again and let Face ID see you: accepted. Each scan asks for Face ID again, even a few seconds later.
3. Quit the app (swipe it away) and open it: Face ID is asked to connect (a new handshake). Cancel it: the
   phone stays on **Not connected** and doesn't ask again on its own. **Connect now**: Face ID again.

### B3. Permissions, asked when needed (slide 15)
1. First **Scan checkpoint**: the consent screen comes before any location prompt. **J'ai compris,
   continuer**: iOS asks for the location, "While Using the App" only (no "Always" choice at any time).
2. Settings › Privacy & Security › Location Services › QR Rounds: "While Using the App" (or "Never"),
   never "Always". The location arrow shows in the status bar only for a moment at each scan.
3. Turn **Precise Location** off for the app: the round screen says zones can't be checked. Turn it back on.
4. Settings › Privacy & Security › Local Network › QR Rounds off: the app says local network access is
   off. Turn it back on: it connects at the next try.
5. Settings › QR Rounds › Camera off, then scan: "Camera access is off for QR Rounds…". Turn it back on.

### B4. Zones and fakes (at your test site)
1. At "Garage" (zone 30 m), scan its code: accepted, with no warning.
2. From more than 30 m away (a photo of its code): refused by the station, "the phone was N m from the
   checkpoint, and its zone allows M m".
3. Print or display a code from a second station: refused on the phone; **no** Face ID, no location arrow.
4. A QR code that is a web address: "This QR code is not a QR Rounds checkpoint." Nothing opens.

### B5. Data protection (slide 19)
1. Open the app switcher on the round screen: the card shows the cover, not names or results.
2. Long-press texts in the app: nothing can be copied (no copy menu on results, fingerprints or the
   comparison code). The name field is the only text you can select: it's what you typed.
3. Restart the iPhone, unlock it, open the app: still paired, "Scans signed" kept, scans accepted (the
   counter came back from the Keychain).
4. Mac › Console.app, select the iPhone, search `QRRoundsGuard`, then pair and scan: no name, position,
   code or key in clear; any value shows as `<private>`.
5. Delete the app, then install it again from Xcode, and write down whether it is still paired. iOS may
   keep an app's Keychain items after the app is deleted, and Apple doesn't promise either way: that's why
   Settings › **Unpair this iPhone** exists, and why the guide says to unpair before deleting the app.
   Unpair, revoke the phone on the station, and pair again before going on.

### B6. Network loss during a round
1. Scan, and turn on Airplane Mode (Control Center) right after Face ID. Within about 10 seconds: **No
   answer**, "The connection ended before the station answered: this scan may not count…", then **Not
   connected**. (If the scan reached the station first, it shows **Accepted**: that's fine too.) Turn
   Airplane Mode off: the phone connects again at its next try (Face ID), and the station's log shows
   whether that scan arrived. Scan again: accepted.
2. Lock the iPhone during a round for one minute, then unlock: the app reconnects if needed (Face ID).
   Nothing runs while it is locked (no location arrow).

### B7. Face ID set up again (optional: it resets the tester's Face ID)
1. Settings › Face ID & Passcode › **Reset Face ID**, then set it up again. (Adding an alternate
   appearance changes the enrolled faces too.)
2. Quit the app and open it. Write down which of these you get (both are correct, fail secure):
   - the start-up screen "QR Rounds can't start", with "This iPhone's key can't be used any more…"; or
   - connecting fails with "Cancelled: the guard did not confirm (Face ID), so nothing was sent.", even
     when you look at the iPhone, and the hint that a new Face ID set-up disables the key for good. The
     phone doesn't try again on its own.
3. **Unpair this iPhone** (start-up screen or Settings), revoke the old phone on the station, pair again:
   scans work, with a new fingerprint.
