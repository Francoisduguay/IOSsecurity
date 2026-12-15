# Cross-audit report: QR Rounds

| | |
|---|---|
| Audited app | QR Rounds — `QRRoundsGuard` (iOS) + `QRRoundsStation` (macOS), bundle IDs `com.sunnysoyer.qrrounds.*` |
| Audited group | Jesy Crouvisier, Francois Duguay, Maria Khvatova, Yahya Hijazi, Sunny Soyer |
| Auditors | (our group) |
| Commit audited | `824d61c` (branch `main`), repo `Francoisduguay/IOSsecurity` |
| Build tested on | iOS Simulator (iPhone 17 Pro, iOS 26.4) + macOS, Xcode 27.2, Swift 6.4.2 |
| Audit date | 2026-12-15 |
| Reference | OWASP MASVS v2, their own [`docs/audit/checklist.md`](docs/audit/checklist.md) |
| Method | Full source review + their 257 unit tests (all pass) + 10 proof-of-concept tests written against their own Core + a clean Xcode build and launch of the guard app |

---

## 1. Summary

This is a **strong, carefully built project**. The cryptography is textbook-correct CryptoKit used in
documented constructions (signed ephemeral ECDH, HKDF key schedule, per-direction AES-GCM with a
counter nonce, ECDSA with per-purpose domain-separation labels, constant-time HMAC pairing proof). We
found **no cryptographic defects, no hard-coded secrets, no obsolete primitives, and no made-up
dependencies.** Input validation is thorough and ordered cheap-checks-first, the Keychain usage is
"this-device-only", the privacy manifest and permission texts are present and minimal, and the macOS
app is sandboxed with **outgoing network turned off**. The security *design* is genuinely good and
honestly documented, including a residual-risk table.

The weaknesses we found are in **availability, operational correctness, and the gap between stated
properties and actual behaviour**, not in the crypto core. The most important:

1. The station **never notices a guard whose connection drops silently** (no application-level
   heartbeat / idle timeout), yet J1 claims "the station raises an alert when a guard disconnects
   during a round." The alert that catches a guard who stops mid-round can be missed for a long time.
2. An **unauthenticated device on the Wi-Fi can flood the round log and flush the alert buffer**: the
   per-minute rate limit that the DoS design relies on covers one refusal path but **not** failed
   pairings, which append + raise an alert with no limit. Real "Scan refused" alerts get evicted.
3. A guard walking more than **5 minutes between checkpoints** has their honest scan **refused** (the
   one-time challenge expires and is only re-issued on reconnect or after a scan), producing false
   "Scan refused" alerts during normal operation.
4. The headline promise — "prove you were physically at the checkpoint" — holds only when the
   supervisor sets a **zone**, which is **off by default** and defeated by GPS spoofing. This is
   documented, but the exposure in the default configuration is large.

There is also a **process finding**: despite team rule #1 and the brief's "review history" deliverable,
all nine pull requests were merged by their author with **zero reviews and zero review comments** on
GitHub, and the `main` branch has no protection. The "Reviewed by" lines exist only in `PROMPT_LOG.md`.

| Severity | Count |
|---|---|
| Critical | 0 |
| High | 0 |
| Medium | 6 |
| Low | 4 |
| Info | 3 (good points) |

---

## 2. Scope and method

- **In scope:** both apps, their shared `Core` Swift package, the local-network link between them, and
  the security dossier (J1, J2, requirements, privacy, prompt log).
- **Out of scope (we respected their J1 boundaries):** breaking the Secure Enclave / Face ID / CryptoKit,
  physical control of the station Mac, jailbreak internals. Where a finding sits on that boundary we say so.
- **Method:**
  - Code review of all of `Core/`, both apps, Info.plists, entitlements, the Xcode build settings and docs.
  - Ran their suite in a throwaway copy: `cd Core && swift test` → **257 tests, 0 failures** on macOS.
  - Wrote **10 proof-of-concept XCTest cases** (`AuditPoC.swift`) against their own `Core` public API and
    test harness; 9 reproduce as written, 1 (F-05) revealed the behaviour is *different and milder* than
    we first guessed — reported honestly below.
  - Built `QRRoundsGuard` and `QRRoundsStation` from a clean checkout in Xcode (both **BUILD SUCCEEDED**,
    one pre-existing always-true-cast warning in `ViewSupport.swift`), and **launched the guard app** in
    the Simulator to confirm it runs and matches the documented pairing screen.
- **Limits:** no jailbroken device and no real iPhone, so Face ID / Secure Enclave / camera / real-GPS
  behaviour rests on code review + their manual-test plan, exactly as they state. Our PoCs exercise the
  `Core` logic layer; where real-OS behaviour (TCP keepalive, NWConnection) matters we flag it.

---

## 3. Severity scale

| Severity | Meaning |
|---|---|
| Critical | Breaks the main security promise with little effort |
| High | Serious impact, needs some conditions (physical access, same Wi-Fi, a moment) |
| Medium | Weakens a protection, contradicts a stated property, or a serious issue that is hard to exploit |
| Low | Small impact, defense-in-depth, documented-but-worth-restating |
| Info | Remark or good practice |

---

## 4. Results per MASVS domain

| Domain | Result | Findings |
|---|---|---|
| MASVS-STORAGE | Good; one minimization gap | F-07 |
| MASVS-CRYPTO | **Pass — no findings** | (good points, §6) |
| MASVS-AUTH | Pass | — |
| MASVS-NETWORK | Pass on confidentiality/integrity/replay; availability gaps | F-01, F-02, F-03, F-04 |
| MASVS-PLATFORM | Pass | — |
| MASVS-CODE | Resilience/availability of state | F-05, F-10; process F-06 |
| MASVS-RESILIENCE | As documented (no jailbreak detect, by design) | F-08 |
| MASVS-PRIVACY | Good; two gaps vs their own policy | F-07, F-09 |

---

## 5. Findings

Most severe first. Each one lists the PoC test in `AuditPoC.swift` that reproduces it and the observed
output.

### F-01 (Medium): the station never alerts on a silently dropped guard connection

| | |
|---|---|
| Domain | MASVS-NETWORK / availability (STRIDE: Denial of service, Repudiation) |
| Severity | Medium |
| Where | `Core/Sources/QRRoundsCore/StationLink.swift` `tick()` (~L247–265); claim in `docs/J1-scope-and-stride.md` (Out of scope / DoS rows) |
| Status | Open |

**Description.** `StationLink.tick()` only times out connections in `awaitingHello`, `awaitingIdentity`
and `awaitingApproval`. A fully `connected` session has **no application-level idle timeout and no
heartbeat.** If a guard's phone dies, is switched off, leaves Wi-Fi range, or is force-killed without a
clean TCP FIN, the station keeps the session in `connectedGuards`, believes the guard is present, and
**never raises `guardDisconnectedDuringRound`.** J1 states the station "raises an alert when a guard
disconnects during a round" as the mitigation for a guard who abandons a patrol — the single most
important supervision signal. In the real app a half-open TCP socket is only reclaimed by OS keepalive
(NWConnection default is on the order of a couple of hours), so the alert can be missed for a very long
time, and permanently in the pure logic.

**Reproduce.** `testF_GuardGoneSilentlyIsStillConnected` — pair a phone, start a 24 h round, advance two
simulated hours of `tick()` with no traffic.
Observed: `connected=1 alerts=0`. The guard is still "connected" and no alert fired.

**Impact.** A dishonest guard can connect at the start of a round, then put the phone in a drawer or pull
the battery; the supervisor sees a green dot and no warning. The property the product is sold on
(knowing when a guard stops) is not delivered for silent drops.

**Recommended fix.** Add an application heartbeat: the station issues a fresh challenge / ping every N
seconds and times out a `connected` session that has sent nothing for, say, 60–90 s (`tick()` already
has the clock and the `openedAt`/last-seen timestamp needed). Raise `guardDisconnectedDuringRound` on
that timeout during a round. A test like `testF…` asserting `connectedGuards.isEmpty` and one alert
after the timeout would prove the fix.

---

### F-02 (Medium): unauthenticated LAN peer floods the round log and flushes the alert buffer

| | |
|---|---|
| Domain | MASVS-NETWORK / MASVS-CODE (STRIDE: Denial of service) |
| Severity | Medium |
| Where | `Core/Sources/QRRoundsCore/StationController.swift` — `record(.pairingFailed…)` (~L385–391) appends a log entry **and** `raise()`s an alert with no rate limit, unlike `connectionRefused()` (~L446) which is limited to `refusalsLoggedPerMinute = 5` |
| Status | Open |

**Description.** The DoS design (J1, J2 "Limits") rests on `refusalsLoggedPerMinute`: refused
*connections* are logged at most 5/minute. But a **failed pairing** takes a different path:
`handleIdentity` with a bad proof closes the connection with `pairing: true`, which the controller turns
into `.pairingFailed` → `append(.pairingFailed)` + `raise(.pairingFailed)` — **every time, unthrottled.**
Any device on the Wi-Fi can complete a handshake (the station's key it pins is *public*, taken from the
on-screen QR), send a random 16-byte "pairing proof", and be refused — each attempt writing a log line
and an alert. Because the alert ring buffer is capped at `maxAlerts = 100` (newest-first), ~100 junk
pairing-failure alerts **evict any genuine "Scan refused" alert** the supervisor hasn't read.

**Reproduce.** `testA_PairingFloodFillsLogAndEvictsAlerts` — one real zoned scan is refused (raising a
genuine alert), then 2000 unauthenticated pairing attempts in the same simulated minute.
Observed: `logged=2000 in one minute; bytes/entry=155; refusedConnections=0; realAlertStillVisible=false`.
The genuine refusal alert is gone; the rate limiter never engaged (`refusedConnections=0`).

**Impact.** An attacker on the site Wi-Fi (an untrusted network, per their own threat model) hides real
security events behind a flood and bloats the encrypted backup (chains with F-05). Defeats the stated
"a flood can't fill the log / hide the rest" mitigation.

**Recommended fix.** Route pairing failures from unidentified connections through the same per-minute
counter as `connectionRefused`, and/or don't `raise()` an alert for a wrong-proof pairing from an
unapproved key (log-count only). Keep a separate, low cap on pairing-failure alerts per minute.

---

### F-03 (Medium): honest scans are refused when checkpoints are more than 5 minutes apart

| | |
|---|---|
| Domain | MASVS-NETWORK / correctness (availability) |
| Severity | Medium |
| Where | `Core/Sources/QRRoundsCore/ScanChallenges.swift` `lifetime = 300` (L18); the station issues a challenge only on connect and with each scan *result* (`StationLink.handleScan`, `startScanning`) — never periodically |
| Status | Open |

**Description.** Each phone holds one outstanding challenge, valid 5 minutes and single-use. A new one
arrives **only** when the phone connects or receives a scan result. If a guard stays connected but walks
more than 5 minutes between two checkpoints (ordinary on a large site), the held challenge has expired by
the next scan, and the station refuses it with `expiredChallenge` — a **red "Scan refused" line and an
alert for a perfectly honest scan.** The phone does not automatically fetch a fresh challenge while idle;
recovery needs a disconnect/reconnect.

**Reproduce.** `testC_ChallengeExpiresWhileWalking` — pair, add a checkpoint, advance 6 minutes of
healthy `tick()` on both sides, then scan.
Observed: `Refused: the scan's challenge had expired (more than 5 minutes old). alerts=1`.

**Impact.** False refusals during normal patrols erode trust in the log and, combined with F-02,
make real refusals harder to spot. On any site with legs >5 min this breaks basic operation.

**Recommended fix.** Have the station re-issue a challenge on an idle timer (e.g., every 2–3 min) so a
connected phone always holds a fresh one; or let the phone request a fresh challenge before a scan whose
held challenge is near expiry; or widen `lifetime` and document the trade-off. A heartbeat (F-01) could
carry the refreshed challenge.

---

### F-04 (Medium): the phone can hang in "connecting" indefinitely

| | |
|---|---|
| Domain | MASVS-CODE / availability |
| Severity | Medium |
| Where | `Core/Sources/QRRoundsCore/GuardController.swift` — `connectionReady()` clears `connectingSince` (~L284); status becomes `.ready` only on `.readyToScan`; there is no timeout covering "handshake done, identity sent, first challenge not yet received" |
| Status | Open |

**Description.** On a reconnect the phone sends its identity and moves `PhoneLink` to `.connected`, but
`GuardController.status` stays `.connecting` until the station's first `scanChallenge` arrives. The 15 s
`connectTimeout` was already cleared at `connectionReady()`, and the 10 s answer timeout only applies to
an in-flight scan. So if that first challenge frame is lost (flaky Wi-Fi, a station that accepted the
phone then stalled), the phone is stuck in `.connecting` **forever** while foregrounded — no retry, no
error, the Scan button greyed out.

**Reproduce.** `testE_PhoneStuckConnectingForever` — pair, cut, reconnect but drop station→phone frames
right after the phone signs its identity; run an hour of `tick()`.
Observed: `phone status one hour later: connecting`.

**Impact.** A guard believes they're connecting and can't scan; nothing recovers it but a manual app
restart. Availability / usability defect that also hides a real outage.

**Recommended fix.** Keep a deadline covering the whole "connecting" status (from `connect()` until
`.ready`), not just socket-open; on expiry close the link and go to `.disconnected(retryAt:)` so the
normal backoff resumes. A PoC like `testE…` asserting `.disconnected` after the timeout proves it.

---

### F-05 (Medium): unbounded backup growth; whole-file rewrite each save; self-brick near 256 MiB

| | |
|---|---|
| Domain | MASVS-STORAGE / availability |
| Severity | Medium |
| Where | `Core/Sources/QRRoundsCore/StationLog.swift` (no entry-count cap, only 60-day retention); `BackupFile.swift` `maxFileSize = 256*1024*1024` (L23) and `BackupStore.save` rewrites the full file atomically (L135–145); driven on the main actor in `StationModel.save()` |
| Status | Open |

**Description.** The log is bounded only by *time* (60 days), never by *count*. An attacker-driven flood
(F-02) or a misbehaving paired phone can add hundreds of thousands of entries well within 60 days. Every
change re-encrypts and rewrites the entire backup file (`options: .atomic`) on the main actor. As the
file grows this costs seconds per save; approaching the 256 MiB read cap the station eventually **refuses
to load its own backup** (`.tooLarge`) and won't start — i.e. a self-inflicted brick that the supervisor
can only clear by setting the file aside and losing the log.

**Reproduce.** `testB_OversizedBackupIsWrittenThenRefusedAtNextLaunch` — build a log of ~1.6 M entries
and save it. *(Honest correction to our first hypothesis:* at 241 MiB the file is **under** the 256 MiB
cap, so the next launch loads it fine — the brick only triggers *beyond* 256 MiB. The real, reproduced
problem is the cost and unboundedness.)*
Observed: `saved without error: 241 MiB, one save takes 7.9 s`. A single save blocked for ~8 seconds and
the file grows without limit until the hard cap.

**Impact.** Multi-second main-actor saves freeze the station UI; unbounded growth bloats disk; crossing
256 MiB makes the station un-startable. Chains with F-02 (an on-network attacker drives the growth).

**Recommended fix.** Cap log entries by count (ring-buffer the oldest beyond, say, 50 k) in addition to
the time retention; move the encrypt+write off the main actor; consider incremental/append persistence
instead of full rewrite, or at least throttle saves. Add a test asserting the entry count stays bounded
under a flood.

---

### F-06 (Medium, process): no enforced review history — all PRs self-merged, no branch protection

| | |
|---|---|
| Domain | Deliverable (brief slide 20 "Dépôt Git avec historique de revues"; team rule #1; AI rule "a human validates every merge") |
| Severity | Medium (affects the graded deliverable, not a code vuln) |
| Where | GitHub `Francoisduguay/IOSsecurity` PRs #1–#9; `main` branch protection |
| Status | Open |

**Description.** All nine pull requests were **merged by their own author** (`pushmodecracker23`) with
**0 GitHub reviews and 0 review comments**; `GET /branches/main/protection` returns 404 (no protection).
The brief requires a *Git repo with review history* and "un humain valide chaque fusion"; team rule #1
requires another member's approval per PR. The only evidence of review is the self-written "Reviewed by"
lines in `PROMPT_LOG.md`, which GitHub does not corroborate. (We note PR #9 was authored by `SunnyBara`
and still merged by `pushmodecracker23` with no review.)

**Reproduce.** `gh pr list --state all --json reviews` → every PR shows `reviews: []`.

**Impact.** For the grade, the "review history" deliverable is effectively absent. For security, nothing
mechanically enforces the "no crypto merged unreviewed" rule they set themselves.

**Recommended fix.** Enable branch protection on `main` requiring ≥1 approving review; have teammates
submit real GitHub reviews (even retroactively on a tidy-up PR) so the history exists before the defense.

---

### F-07 (Low): precise location collected and stored for checkpoints without a zone

| | |
|---|---|
| Domain | MASVS-PRIVACY / STORAGE (data minimization, GDPR) |
| Severity | Low |
| Where | `GuardController.scan` always returns `[.readPosition]` (~L368) regardless of zone; `positionRead` only blocks *sending* when `zone != nil && fix == nil`; the fix is embedded in the signed report and stored in the backup for 60 days. Contradicts `docs/privacy-gdpr.md` §2 ("Checkpoints without a zone don't need a GPS reading at all") |
| Status | Open |

**Description.** For a no-zone checkpoint the phone still reads the GPS (if consent was given) and the
precise lat/long is signed into the scan report and retained 60 days, even though their own privacy doc
says such checkpoints don't need a position. The round-log *line* hides it, but the signed evidence
stores it.

**Reproduce.** `testG_PositionCollectedWhereNotNeeded`.
Observed: no-zone checkpoint, stored position `GeoFix(latitude: 45.0, longitude: 5.0, accuracyMeters: 5.0)`.

**Impact.** Collects and retains precise employee location beyond stated necessity — a GDPR minimization
gap and a direct contradiction of their own documentation.

**Recommended fix.** Skip `.readPosition` when `pendingCheckpoint?.zone == nil` (send with `location:
nil`), matching the documented behaviour. One-line change plus a test.

---

### F-08 (Low): physical-presence guarantee is opt-in (zones off by default) and GPS-spoofable

| | |
|---|---|
| Domain | MASVS-RESILIENCE (STRIDE: Spoofing) |
| Severity | Low (documented residual risk; restated for completeness) |
| Where | `CheckpointsView.swift` AddCheckpointSheet — zone toggle defaults **off**; `ScanVerifier` accuracy cap `accuracyCapMeters = 50` widens any zone by the phone's *claimed* accuracy |
| Status | Accepted risk (documented), worth restating |

**Description.** The app's headline promise is "prove you were physically at the checkpoint." That holds
only for checkpoints with a **zone**, which is **off by default** when adding one; a no-zone checkpoint
accepts a photographed code scanned from anywhere, as long as the phone is connected (challenge) and
Face ID passes. For zoned checkpoints the guarantee depends on GPS, which a jailbroken phone or GPS
spoofer defeats; and a phone may *claim* up to 50 m accuracy to widen every zone by 50 m. The team
documents all of this honestly (the no-zone UI even says "a photo of its code would work anywhere").

**Reproduce.** `testD_WholeRoundFromOneChairWithPhotos` — month-old photographed codes, phone never
moves, reports 50 m accuracy, five 30 m-radius checkpoints 39 m apart + one no-zone.
Observed: all six `Accepted`, `outcome=completed`, `warnings=[]` — a full round "completed" from one
chair with month-old photos.

**Impact.** In the default configuration the core promise is not enforced. Documented, so not a hidden
flaw, but the gap between promise and default is large.

**Recommended fix.** Default the zone toggle **on** (or warn when a round contains no-zone checkpoints);
set a plausibility floor on reported GPS accuracy; surface a prominent "unverified presence" marker on
no-zone accepted scans. At minimum, state the limitation at the top of the demo.

---

### F-09 (Low): right-to-erasure has no "dispute hold" despite the documented policy

| | |
|---|---|
| Domain | MASVS-PRIVACY / Repudiation |
| Severity | Low |
| Where | `StationController.deleteEntries(ofGuard:)` (~L259) deletes immediately and `round?.forgetGuard` nulls the guard's current-round visits; no hold flag. `docs/privacy-gdpr.md` §5/§9 promise entries "linked to a dispute … kept until the dispute is closed" and a "frozen" restriction state (art. 18) |
| Status | Open |

**Description.** The privacy doc promises a restriction/"frozen" state and retention of
dispute-linked entries, but the code offers only immediate, irreversible deletion of a guard's entries
(evidence included), even for the guard in a currently running round. No art. 18 "restriction" exists.

**Reproduce.** `testH_EraseEvidenceDuringRound` — accept a scan, then `deleteEntries` for that guard mid-round.
Observed: `scans=0`, log keeps only "2 entries about one guard were deleted."

**Impact.** A guard could invoke erasure to destroy evidence of a contested round; the documented
dispute-hold that should prevent this is not implemented.

**Recommended fix.** Implement the art. 18 "frozen" state the doc describes; block/deny erasure of
entries flagged as dispute-linked; require export-before-erase. Even a documented "not implemented yet"
in the code would close the doc↔code gap.

---

### F-10 (Low): round numbers are reused after retention

| | |
|---|---|
| Domain | MASVS-CODE / integrity of records |
| Severity | Low |
| Where | `StationController.startRound` `(round?.number ?? 0) + 1` (~L312); `applyRetention` sets `round = nil` (~L475) |
| Status | Open |

**Description.** The next round number derives from the *current* `round?.number`. Once retention clears
an old ended round (`round = nil`), the counter resets, so a later round is again "Round 1". Exports and
old log lines then reference two distinct rounds by the same number.

**Reproduce.** `testI_RoundNumberReusedAfterRetention`.
Observed: `second round number: 1`.

**Impact.** Ambiguous references in evidence/exports across the 60-day boundary. Low, but relevant to a
system whose value is auditability.

**Recommended fix.** Persist a monotonic `lastRoundNumber` in the backup independent of whether the last
round is still retained.

---

## 6. Good points

Fair credit — these are done well and worth stating for the grade:

- **MASVS-CRYPTO: clean.** CryptoKit only; AES-256-GCM with per-direction keys and a counter nonce
  (never reused), random nonce for the backup; ECDSA P-256 and HMAC-SHA256 with **distinct
  domain-separation labels** for every signature/MAC/derivation; HKDF salted with the transcript hash;
  signed ephemeral ECDH (TLS 1.3 / SIGMA pattern) with the pinned station key; constant-time pairing
  proof. We tried and could not find a crypto defect. `SecureRandom` centralises CryptoKit's CSPRNG.
- **No hard-coded secrets, no obsolete primitives (no MD5/SHA-1/ECB/fixed IV), no invented packages.**
  `Core` has zero third-party dependencies; APIs are real.
- **Input validation is disciplined** — size-first, then format/version/range, then signatures; frames
  capped at 64 KiB from the header; names reject control/invisible characters; GPS plausibility checks;
  JSON verified over exact received bytes (never re-encoded).
- **Storage & platform:** Keychain items are `WhenUnlockedThisDeviceOnly`, non-synchronizable; guard key
  in the Secure Enclave with `.biometryCurrentSet` + `.privateKeyUsage` (no `if success` to patch); app
  switcher cover; station is sandboxed with **outgoing network disabled**; privacy manifest present and
  accurate; no `print()` and `os.Logger` values marked `.private`.
- **Fail-secure habits:** unreadable backup never overwritten; accepted scan persisted before the phone
  is told "accepted"; counter saved before a scan leaves; cancelled Face ID sends nothing.
- **Honesty:** a real residual-risk table, "Partly"-marked requirements, and a mutation-testing record.

---

## 7. Conclusion

A well-engineered, honestly documented project with a solid cryptographic core and no injection/crypto/
secret findings. The issues that matter are **operational**: the station can't tell when a guard
silently disappears (F-01), an on-network attacker can bury real alerts (F-02), honest scans fail on
large sites (F-03), the phone can wedge while connecting (F-04), and the backup grows unbounded with
multi-second saves (F-05) — plus the missing review history (F-06) that the grade asks for.

**Top three to fix first:**

1. **F-01** — add a station-side heartbeat / idle timeout so a dropped guard is detected and alerted
   during a round (it's the product's core supervision promise).
2. **F-02** — rate-limit failed pairings on the same path as refused connections, and stop them evicting
   genuine alerts.
3. **F-06** — turn on branch protection and record real GitHub reviews so the "review history"
   deliverable actually exists before the defense.

*Reproduction:* the 10 PoC tests are in `AuditPoC.swift`; drop it into
`Core/Tests/QRRoundsCoreTests/` and run `cd Core && swift test --filter AuditPoC`. They pass against the
audited commit (F-05 documents the one hypothesis we corrected during testing).
