# Station app: manual tests

Run these after [SETUP.md](SETUP.md), on the Mac. Part A needs only the Mac. Part B needs the guard's
iPhone app (phase 4). Write the date, the macOS and Xcode versions, and every result (pass, or what
happened) in the pull request.

Use made-up names only ("Main entrance", "Garage", "Guard One"). When a test needs a real position (the
zone tests at a test site), don't write that position in the repository, the pull request or a
screenshot.

The backup file is in
`~/Library/Containers/<bundle ID>/Data/Library/Application Support/QRRounds/station.qrrbackup`.
Below, `$BACKUP` stands for that path:

```sh
BACKUP="$HOME/Library/Containers/<bundle ID>/Data/Library/Application Support/QRRounds/station.qrrbackup"
```

## A. Mac only

### A1. Keys and identity
1. First launch: **Station** shows a fingerprint (8 groups of 4 hex digits) and the Bonjour name
   `QR Rounds XXXX`, where XXXX is the fingerprint's first 4 digits.
2. `dns-sd -B _qrrounds._tcp` lists `QR Rounds XXXX`.
3. Quit and open again: same fingerprint, same name.
4. Keychain Access › "Local Items" (or "iCloud" on some versions): search `QRRoundsStation`. Two items,
   `station-signing-key` and `backup-key`. They are not synced (the app sets "this device only").

### A2. Checkpoints
1. Add "Main entrance" without a zone, and "Garage" with the zone `45,1234` / `5,6789` / `30` (comma
   decimals, as on a French keyboard). Both appear; the log has two "Checkpoint added" lines.
2. Try to add a checkpoint with latitude `abc`, then `91`, then radius `4`. Each one shows a red sentence
   and nothing is added. Also try an empty name, and a name of 61 characters.
3. Select "Garage". Click **New QR code…** and confirm: the QR code on screen changes. The log says its
   older codes no longer work.
4. **Export the codes as a PDF**, save, and open it in Preview: one A4 page per checkpoint, with the name,
   the ID, a sharp QR code and the station's fingerprint. Scan a page with the iPhone Camera app: it
   reads a text starting with `QRR1C.` (a signed checkpoint code), not a website.
5. Delete "Main entrance" (confirm): it disappears; the log says its codes no longer work.

### A3. Rounds and alerts
1. Add back two checkpoints. On **Round**, choose both, set the time limit to 1 min, start. The screen
   shows "Round 1 is running", the countdown, and "0 of 2 checkpoints visited".
2. Wait one minute. The round ends with "reached its time limit". **Alerts** shows "Round not
   completed in time" with the two names. A macOS notification appears with the same generic title and
   "Open QR Rounds Station for the details." **No checkpoint name in the notification.** The log line is
   red.
3. Start a 5-minute round and stop it (confirm): the log says "stopped by the supervisor", with no alert.
4. Dismiss an alert, then **Dismiss all**: the alerts go, the log lines stay.

### A4. Pairing screen
1. Open **Pair a phone**: a QR code and a countdown (5 minutes at most).
2. Stay on the screen for a minute without scanning: the QR code stays the same; only the countdown moves.
   (In a Debug build, the code's text under it stays the same too.)
3. Go to another screen, then come back: the QR code is different (the old one was retired when you left).
4. Leave the screen open for 5 minutes: the code changes by itself.
5. Pair a phone with it: as soon as the phone has connected with the code, the station shows a new one
   (one code, one try).

### A5. Backup: encrypted, never overwritten
1. Quit the app. `head -c 13 "$BACKUP" | xxd` shows `QRR1-BACKUP` then `00 01`.
   `grep -c "Garage" "$BACKUP"` prints `0`: no names in clear.
2. Change one byte (keep a copy first):
   ```sh
   cp "$BACKUP" /tmp/station-copy.qrrbackup
   printf '\x00' | dd of="$BACKUP" bs=1 seek=40 conv=notrunc
   shasum "$BACKUP"
   ```
   Open the app: it refuses to start ("The backup could not be decrypted…"). Quit, run `shasum` again:
   **the same hash** (the file was not overwritten).
3. Open the app again, click **Start a new, empty station…** and confirm. The station starts empty, and
   the folder holds `station-unreadable-<number>.qrrbackup` (the damaged file, kept).
4. Quit. Move `$BACKUP` to the Desktop. Open the app: it refuses to start ("The station's backup file is
   missing…"). Quit, move the file back, open: it starts normally.

### A6. Network abuse (from Terminal, on the same Mac or another one on the network)
1. Find the port: `dns-sd -L "QR Rounds XXXX" _qrrounds._tcp` (look for `:<port>`).
2. Garbage: `head -c 100000 /dev/urandom | nc <mac address> <port>`. The connection is closed. **Log**
   shows one "connection was refused" line with the reason.
3. Flood: `for i in $(seq 1 40); do (sleep 30 | nc <mac address> <port> &) ; done`. **Station** shows at
   most 16 open connections. The log has at most 5 "refused" lines for that minute, then one line
   "N more connection(s) were refused in the same minute". "Connections refused since the start" counts
   them all. After 10 s the idle connections are closed (handshake time limit).
4. While flooding, the app stays responsive and **Pair a phone** still works.

### A7. System log: nothing sensitive
1. Console.app, start streaming, search `QRRoundsStation`. Cause an error (for example A6.2).
2. No guard name, checkpoint name, code, key or position appears in clear (values show as `<private>`).

### A8. Debug-only code text
1. In the Debug build (⌘R), each checkpoint's QR code and the pairing QR code have their text under them,
   in small type, so it can be pasted into the guard app in the iPhone Simulator.
2. Product › Scheme › Edit Scheme… › Run › Build Configuration: **Release**, then ⌘R: the text is gone
   (only the QR codes). Set it back to Debug afterwards.

## B. With the guard's iPhone (phase 4)

### B1. Pairing
1. Open **Pair a phone**. On the phone, scan the code. Both screens show the same 6-digit code ("123 456"),
   and the station shows the name typed on the phone. Click **Approve**. **Guards** shows the guard with a
   green dot and their phone's fingerprint, which the phone also shows. The log says "paired (approved by
   the supervisor)".
2. Pair a second phone, but click **Reject**. The phone says it was refused. The log has a red "Pairing
   failed" line, with **no** alert (it was your own choice).
3. Pair a third time and don't click anything for 2 minutes: refused automatically. Alert "Pairing attempt
   failed" and a notification.
4. Let the phone scan the code, then leave the pairing screen before it connects: refused with "the
   station's pairing screen was closed".

### B2. Scans
1. Start a round with two checkpoints. Scan the first: the phone shows "accepted". The station's log has
   a black line with the guard, the checkpoint and "(round 1)", and the round screen shows it visited, with
   the time and the guard's name.
2. Select that line in **Log**, then **Check this scan's evidence**: green "The evidence is valid…".
   **Check all the evidence**: "All N accepted scans… have valid evidence".
3. Regenerate a checkpoint's code, then scan its old printed code. The phone shows the reason; the log
   line is red; an alert and a notification "Scan refused" appear, with no name in the notification.
4. Scan the second checkpoint: the round ends "completed", with no alert.
5. Zone (at your test site): scan a checkpoint that has a zone from more than its radius away (for
   example a photo of its code). It's refused because the phone is too far.

### B3. Connections
1. During a round, turn off the phone's Wi-Fi: the guard's dot turns grey, and an alert says "Phone
   disconnected during a round".
2. Turn the Wi-Fi back on: the phone reconnects with a new handshake (log: "phone connected").
3. Force-quit the station (⌥⌘⎋) just after an accepted scan. Open it again: the scan is in the log (it
   was saved before the phone was told "accepted").

### B4. The guard's rights (docs/privacy-gdpr.md)
1. **Rename…** a guard: every log line shows the new name, and the log says the name was corrected.
2. **Export the entries…**: the JSON has `stationKey`, `guardKey`, `exportedAt` and only that guard's
   entries, with the evidence of their scans.
3. **Revoke the phone…**: it is disconnected at once, and its next connection is refused. The guard moves
   to "No longer paired, still in the log", where Export and Delete still work.
4. **Delete the entries…**: the guard's lines disappear; one line says how many entries were deleted,
   without the name. The round screen shows their visit "by a guard whose entries were deleted".

Retention (entries older than 60 days deleted at launch and every day) is unit-tested in Core
(`testRetentionDeletesOldEntries`). It can't be checked by hand without changing the Mac's clock, so don't.
