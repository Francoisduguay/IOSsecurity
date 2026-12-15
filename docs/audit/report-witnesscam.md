# Cross-audit report: WitnessCam

| | |
|---|---|
| Audited app | WitnessCam (iOS: Expo / React Native + Swift module `witness-capture`) and WitnessHub (macOS) |
| Audited group | GitHub: DemoxDev, Nadir Koudri, DOOMGAP, GazoUtopie |
| Auditors | Jesy Crouvisier, Francois Duguay, Maria Khvatova, Yahya Hijazi, Soyer Sunny |
| Commit audited | `main` @ `5d17185` (no `j4-audit` tag) |
| Build tested on | None: source code review |
| Audit date | 2026-12-15 |
| Reference | OWASP MASVS v2, [`checklist.md`](checklist.md) |

## 1. Summary

The crypto is solid: Secure Enclave keys, HPKE sealing to the Mac, a pinned and mutually authenticated channel,
and signed receipts in a hash chain. We found no way to read, change or forge a capture in transit or at rest.

The README promises that a photo was not "taken by someone else" or "backdated". The code does not deliver
that:
- the capture key signs without Face ID (F-01);
- the time comes from the phone clock (F-02);
- the GPS position is not checked (F-03).

| Severity | Count |
|---|---|
| Critical | 0 |
| High | 1 |
| Medium | 2 |
| Low | 6 |
| Info | 1 |

## 2. Scope and method

- **In scope:** iPhone app (`app/`, `src/`, `modules/witness-capture/ios/`), Mac hub (`mac-hub/`),
  `docs/PROTOCOL.md`, `app.config.ts`.
- **Out of scope:** Android module, Expo Go demo mode (disabled in release: `DEMO_MODE = __DEV__ && ...`),
  UI kit.
- **Method:** code review of all key, crypto, network, storage and permission code against the MASVS checklist.
- **Limits:** we had no Mac or iPhone for this audit. Nothing was built or run, including their tests. Every
  result comes from the code; the steps to reproduce are still to be run on a device.

## 3. Severity scale

| Severity | Meaning |
|---|---|
| Critical | Breaks the main security promise with little effort |
| High | Serious impact, needs a condition (physical access, same Wi-Fi) |
| Medium | Weakens a protection, or serious but hard to exploit |
| Low | Small impact, defense in depth |
| Info | Remark, no direct risk |

## 4. Results per MASVS domain

✅ pass · ❌ fail · ➖ not applicable · ❓ not tested

| Domain | Result | Findings |
|---|---|---|
| STORAGE | S1 ✅ S2 ✅ S3 ✅ S4 ✅ S5 ✅ S6 ❌ | F-05 |
| CRYPTO | C1–C6 ✅ | none |
| AUTH | A1 ❌ A2 ❌ A3 ✅ A4 ✅ | F-01, F-04, F-06 |
| NETWORK | N1–N5 ✅ (not checked with Wireshark) | F-07 |
| PLATFORM | P1 ✅ P2 ✅ P3 ➖ P4 ✅ P5 ✅ | F-08 |
| CODE | Q1 ✅ Q2 ❓ Q3 ❓ Q4 ✅ Q5 ✅ | none |
| RESILIENCE | R1 ❌ R2 ✅ R3 ❌ R4 ❌ | F-02, F-03, F-10 |
| PRIVACY | V1 ✅ V2 ✅ V3 ❌ V4 ❌ V5 ✅ V6 ❌ | F-09 |

## 5. Findings

### F-01: Captures are signed without Face ID

| | |
|---|---|
| Domain / severity | AUTH (A1, A2) / **High** |
| Where | `modules/witness-capture/ios/DeviceKeys.swift:182` |
| Status | Open |

The capture and identity keys are created with `[.privateKeyUsage]` only: no `.userPresence` and no
`.biometryCurrentSet`. They sign silently whenever the phone is unlocked. A signature proves "this phone,
unlocked". It does not prove "this person".

**Reproduce:** pair the phone and unlock it. Hand it to someone else, who takes a photo. On the Mac, unlock the
vault: every check is green and the photo is attributed to the owner.

**Impact:** anyone with a few seconds of access to the unlocked phone can create evidence in the owner's name.

**Fix:** create the capture key with `[.privateKeyUsage, .biometryCurrentSet]`. Sign with an `LAContext` whose
`touchIDAuthenticationAllowableReuseDuration` is 60 s, so one Face ID covers a short capture session. Test:
enrol a new face, and signing must then fail.

### F-02: Capture time comes from the phone clock, so a capture can be backdated

| | |
|---|---|
| Domain / severity | RESILIENCE (R3) / **Medium** |
| Where | `modules/witness-capture/ios/CapturePipeline.swift:192-197`; `mac-hub/Sources/WitnessHubCore/Audit.swift:204, 287` |
| Status | Open |

`capturedAt` is `Date()` on the phone. The hub refuses only two cases:
- a time more than 120 s after reception;
- a time earlier than the previous capture.

Any time in between passes. The capture only gets the "Delayed upload" badge, the same as a normal offline
upload.

**Reproduce:** take a capture on day 1 at 09:00. On day 2, set the phone clock to day 1 at 10:00, take a
capture, restore the clock and upload. The Mac shows every check green, marked "Delayed upload".

**Impact:** the owner can claim any time since their last capture.

**Fix:** on each session, the hub sends a signed `time-anchor` (hub time and nonce), which the phone puts in each
manifest. Also put `ProcessInfo.systemUptime` and a boot ID in both the anchor and the manifest. From those, the
hub computes the real elapsed time and flags a time that doesn't fit.

### F-03: The GPS position is not checked

| | |
|---|---|
| Domain / severity | RESILIENCE (R4) / **Medium** |
| Where | `src/features/camera/sensors.ts:54-65`; `modules/witness-capture/ios/WitnessCaptureModule.swift:100-110` |
| Status | Open |

JS reads the position (`expo-location`) and passes plain numbers to the native module, which signs them.
`CLLocation.sourceInformation.isSimulatedBySoftware` and `isProducedByAccessory` (iOS 15+) are never read. The
Mac shows the position on a map in the "Signed manifest" section, so it reads as verified.

**Reproduce:** run a development build from Xcode, choose Debug › Simulate Location › any city, and take a
photo with location on. The Mac shows that city, and every check is green.

**Impact:** the owner can claim they were on site when they were not.

**Fix:** read the position natively, put `isSimulatedBySoftware` and `isProducedByAccessory` in the manifest,
and show "location claimed by the phone" in orange on the Mac.

### F-04: Face ID before re-pairing or wiping is only a boolean

| | |
|---|---|
| Domain / severity | AUTH (A1) / Low |
| Where | `src/features/camera/device.ts:18-19` |
| Status | Open |

`confirmIdentity` returns `authenticateAsync().success`, and nothing ties it to a key. On a jailbroken phone,
Frida can force it to `true`. The attacker can then re-pair the phone to their own Mac, so every future capture
goes to them. There is no jailbreak detection, and no decision about it is written down.

**Reproduce:** on a jailbroken phone, hook `-[LAContext evaluatePolicy:localizedReason:reply:]` to reply
`YES`, then Settings › Re-pair. No prompt appears.

**Fix:** read a Keychain item protected by `.biometryCurrentSet` before re-pairing or wiping. Record the
jailbreak decision in `DECISIONS.md`.

### F-05: Sealed evidence is included in iCloud and Finder backups

| | |
|---|---|
| Domain / severity | STORAGE (S6) / Low |
| Where | `modules/witness-capture/ios/CapturePipeline.swift:55-58`; wrong comment in `src/core/storage/vault.ts:6-8` |
| Status | Open |

The blobs are in `Documents/evidence-v2/`, which iOS backs up. `isExcludedFromBackup` is never set, although the
comment in `vault.ts` says the folder is excluded. The content stays encrypted, but copies of the evidence leave
the phone.

**Reproduce:** take a capture offline, make an encrypted Finder backup, and open it with iMazing.
`Documents/evidence-v2/*.wcs` is there.

**Fix:** set `isExcludedFromBackup = true` on the folder in `EvidenceFolder.url()`, and correct the comment.

### F-06: Without a Secure Enclave, the hub's vault key has no access control

| | |
|---|---|
| Domain / severity | AUTH (A1) / Low |
| Where | `mac-hub/Sources/WitnessHubCore/Keys.swift:113-123, 153-156` |
| Status | Open |

On an Intel Mac without T2, or in a VM, the vault key is a raw Keychain item with no `SecAccessControl`.
"Unlock" checks only `context != nil` inside the app. Code running inside the hub process (an injected dylib, a
debugger) reads the key without Touch ID. The Secure Enclave path is not affected.

**Fix:** add `.userPresence` access control to the item and read it with `kSecUseAuthenticationContext`. Or
refuse to run without a Secure Enclave.

### F-07: Any device on the Wi-Fi can block uploads

| | |
|---|---|
| Domain / severity | NETWORK / Low |
| Where | `mac-hub/Sources/WitnessHubCore/HubServer.swift:68` (16 connections in total), `:127-131` (5 s before an unauthenticated socket is closed) |
| Status | Open |

The 16-connection limit counts unauthenticated sockets too. A host on the same Wi-Fi that opens 16 sockets
every 5 s blocks every phone. Captures stay queued on the phone, so none are lost.

**Reproduce:** from another machine, run
`while true; do for i in $(seq 16); do websocat -b ws://<hub-ip>:8443 </dev/null & done; sleep 4; done`,
then try to upload from the phone: it is refused.

**Fix:** allow at most 4 unauthenticated sockets, limit each source IP, and close an unauthenticated socket
after 2 s.

### F-08: The native module signs any message with the identity key

| | |
|---|---|
| Domain / severity | PLATFORM, CODE / Low |
| Where | `modules/witness-capture/ios/WitnessCaptureModule.swift:28-33` |
| Status | Open |

`signIdentity` signs any bytes JS sends. A compromised npm dependency (42 direct ones) could open hub sessions
as this phone. It can't forge captures, because the capture key is never exposed to JS.

**Fix:** sign only messages that start with `witnesscam/v2/auth` and are exactly 148 bytes long (18 + 65 + 65).

### F-09: The hub never deletes data, and the app has no privacy manifest

| | |
|---|---|
| Domain / severity | PRIVACY (V3, V4, V6) / Low |
| Where | `mac-hub/Sources/WitnessHubCore/Ledger.swift`; no `PrivacyInfo.xcprivacy` |
| Status | Open |

Captures, including the inspector's precise GPS position, are kept on the Mac forever. There is no way to export
or delete one device's data (GDPR arts. 5(1)(e), 15, 17). The App Store requires a privacy manifest, and the app
has none.

**Fix:** set a retention period (the CNIL's reference is 2 months for employee location data) and purge daily.
Add "export / delete this device's captures" to the hub, and set `ios.privacyManifests` in `app.config.ts`.

### F-10: Access to the Mac session is enough to rewrite and re-sign the hub log

| | |
|---|---|
| Domain / severity | RESILIENCE / Info |
| Where | `mac-hub/Sources/WitnessHubCore/Keys.swift:85-88`; `HubEngine.swift:404-412` |
| Status | To confirm: accepted risk? |

The hub key signs with no one present, which is needed for unattended receipts. As a result, any process running
as the Mac user can edit `ledger.json` and re-sign the chain. The phone deletes its copy after the receipt, so
nothing outside the hub can prove the change.

**Fix:** the phone keeps the last signed log head and sends it on each session. The hub alerts when its chain no
longer contains that head.

### Remark (Android, out of scope)

`app.config.ts:130` sets `usesCleartextTraffic: true` for the whole app. A `network_security_config.xml`
limited to local addresses would be tighter.

## 6. Good points

- Standard crypto only (CryptoKit, `@noble/*`). Separate keys per direction, counter nonces, a salt bound to the
  transcript, ephemeral ECDH for forward secrecy.
- Pairing: the hub key is pinned from the QR, and the vault key is signed by it. The 6-digit code covers all
  four keys and the nonce. Both sides confirm, and the QR is single use and lives 120 s.
- No plaintext photo is written on the phone, buffers are zeroed after sealing, and the capture key never
  reaches JS.
- The phone deletes a capture only after a signed receipt for its exact hash, and the hub log is a signed hash
  chain.
- Strict parsing on both sides (zod `strictObject`, exact key sets). Sizes are checked before decrypting, and
  every error fails closed.
- Keychain items are `ThisDeviceOnly` and files use `.completeFileProtection`. The app is hidden in the app
  switcher, there are no logs in release, and there are no trackers.
- Debug-only features are excluded from release (`#if DEBUG`, `__DEV__`).

## 7. Conclusion

The channel and storage are well protected. What is missing is proof of **who**, **when** and **where**. Fix
first:

1. **F-01:** bind the capture key to Face ID.
2. **F-02:** a time anchor from the hub plus the uptime.
3. **F-03:** detect a simulated location and show the position as a claim.

## 8. Re-test after fix

| Finding | Date | Commit | Result |
|---|---|---|---|
| F-01 | | | |
| F-02 | | | |
| F-03 | | | |
| F-04 – F-10 | | | |
