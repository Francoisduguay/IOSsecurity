# J4 audit checklist (OWASP MASVS v2)

The 8 MASVS domains (slide 19), with a few concrete checks each and how to test them.
We have the source code and a build, so we mix code review and tests on a device or the Simulator.
MASVS: <https://mas.owasp.org/MASVS/>. Test procedures: <https://mas.owasp.org/MASTG/>.

Tools (no jailbreak needed): Xcode, the iOS Simulator, Console.app, `xcrun simctl`, `strings`,
`otool`, `plutil`, `grep`, a proxy (mitmproxy or Proxyman) on the Mac, Wireshark for local network traffic.

Mark each check: ✅ pass, ❌ fail (→ write a finding), ➖ not applicable, ❓ couldn't test (say why).

Useful commands:

```sh
# Simulator: find the app's data folder
xcrun simctl get_app_container booted <bundle-id> data
# Look for secrets or personal data in the binary
strings -a <App>.app/<App> | grep -i -E 'key|secret|token|password|BEGIN|http'
# Info.plist: permissions and ATS
plutil -p <App>.app/Info.plist
# Linked libraries
otool -L <App>.app/<App>
```

## 1. MASVS-STORAGE: data at rest

| # | Check | How to test | Result |
|---|---|---|---|
| S1 | No secret or personal data in plain files, `UserDefaults`, plists or SQLite | Use the app, then open the data folder (`get_app_container`); `grep -r` for names, coordinates, keys, tokens. Look in `Library/Preferences/*.plist` | |
| S2 | Keys and secrets in the Keychain, with a `ThisDeviceOnly` accessibility | Code: search `kSecAttrAccessible`; refuse `kSecAttrAccessibleAlways*` and non-`ThisDeviceOnly` values for secrets | |
| S3 | Files written with data protection "Complete" | Code: `.completeFileProtection` / `NSFileProtectionComplete` on writes | |
| S4 | No sensitive data in logs | Run the app with Console.app open, filter on the process; code: `print(`, `NSLog`, `os_log` without `privacy: .private` | |
| S5 | Not copied to the clipboard, screenshot / app switcher hidden | Copy a sensitive field; open the app switcher and look at the snapshot | |
| S6 | Sensitive data excluded from backups | Code: `isExcludedFromBackup`; or check what an iTunes / Finder backup contains | |

## 2. MASVS-CRYPTO: cryptography

| # | Check | How to test | Result |
|---|---|---|---|
| C1 | Only standard, current algorithms (AES-GCM, ChaCha20-Poly1305, P-256, SHA-256+, HKDF). No MD5, SHA-1, ECB, DES, RC4 | `grep -r -i -E 'md5|sha1|ecb|des|rc4|Insecure\.'` in the source; review CryptoKit / CommonCrypto calls | |
| C2 | No hard-coded keys, IVs or salts | `grep` for byte arrays and base64 near crypto code; `strings` on the binary | |
| C3 | Random values from a secure source | Code: `SecRandomCopyBytes`, CryptoKit, `SystemRandomNumberGenerator`; refuse `arc4random` for keys, `rand()`, `Int.random` with a seeded generator | |
| C4 | Nonce / IV never reused with the same key | Code: where the AES-GCM nonce comes from; fixed or counter reset = fail | |
| C5 | Private keys generated in the Secure Enclave where possible, never exported | Code: `SecureEnclave.P256`, `kSecAttrTokenIDSecureEnclave`; look for `rawRepresentation` of private keys sent or stored | |
| C6 | No home-made crypto | Review: custom XOR, custom "encryption", signature checks done by hand | |

## 3. MASVS-AUTH: authentication and authorization

| # | Check | How to test | Result |
|---|---|---|---|
| A1 | Biometrics tied to a key, not just a boolean | Code: `LAContext.evaluatePolicy` whose result is only `if success {…}` = bypassable (Frida / debugger). Good: Keychain item or SE key with `SecAccessControl` `.biometryCurrentSet` / `.userPresence` | |
| A2 | Changing enrolled faces invalidates access (if required) | Code: `.biometryCurrentSet` vs `.biometryAny`; on device, add a face / fingerprint and retry | |
| A3 | Sensitive actions checked on the server / peer side, not only in the UI | Send a request without going through the UI (proxy replay, or call the function in a test); see if the other side refuses it | |
| A4 | Session / pairing can be revoked | Unpair or log out, then replay an old request: must be refused | |

## 4. MASVS-NETWORK: communication

| # | Check | How to test | Result |
|---|---|---|---|
| N1 | All traffic encrypted | Wireshark on the Mac / Wi-Fi interface during use; any readable payload = fail | |
| N2 | ATS not weakened | `plutil -p Info.plist`: `NSAllowsArbitraryLoads`, `NSExceptionAllowsInsecureHTTPLoads` | |
| N3 | Peer / server identity checked (certificate, pinning or key fingerprint) | Put mitmproxy in the middle (install its CA on the device): traffic should fail. For a local P2P channel: try to pair with a fake peer, check the fingerprint step | |
| N4 | Replay refused | Capture one message and send it again (proxy replay, or a small script): must be refused | |
| N5 | Tampered message refused | Change one byte of a captured message and resend it | |

## 5. MASVS-PLATFORM: interaction with iOS

| # | Check | How to test | Result |
|---|---|---|---|
| P1 | Only the permissions the app needs, with clear texts | `plutil -p Info.plist`: every `NS…UsageDescription`, `UIBackgroundModes`, "Always" location | |
| P2 | URL schemes / universal links validate their input | Info.plist `CFBundleURLTypes`; on the Simulator: `xcrun simctl openurl booted '<scheme>://…'` with odd or malicious parameters | |
| P3 | WebViews safe | Code: `WKWebView` with JavaScript on, `loadHTMLString` with user data, file access; old `UIWebView` = fail | |
| P4 | No sensitive data exposed through the pasteboard, share sheet, keyboard cache | Code: `UIPasteboard.general`; secure text fields: `isSecureTextEntry`, `textContentType` | |
| P5 | Sensitive screens hidden in the app switcher | Go to the app switcher on a sensitive screen | |

## 6. MASVS-CODE: code quality

| # | Check | How to test | Result |
|---|---|---|---|
| Q1 | Input from outside (QR codes, network, URLs) validated: size, format, types | Feed malformed input: huge QR code, wrong JSON, wrong types, NaN, negative numbers, empty fields. Must be refused cleanly, no crash | |
| Q2 | Dependencies known and up to date | `Package.resolved` / `Podfile.lock`: list them, check for known CVEs (GitHub advisories), unknown or unmaintained packages | |
| Q3 | Unit tests on security code, and they pass | Run them (`swift test` / Xcode ⌘U); remove one check and see if a test fails | |
| Q4 | Release build without debug features | Code: `#if DEBUG` around test tools; no test keys or debug menus in Release | |
| Q5 | Errors fail secure | Corrupted file, wrong key, network cut: the app refuses or stops, and doesn't fall back to "accept" | |

## 7. MASVS-RESILIENCE: reverse engineering and tampering

Low priority for a course app, but check and say what is missing.

| # | Check | How to test | Result |
|---|---|---|---|
| R1 | Jailbreak / debugger detection, or a stated decision not to do it | Code review; on the Simulator, attach LLDB to the running app (`Debug → Attach to Process`) | |
| R2 | No secrets that become usable once the binary is read | `strings` / class names (`nm`, `otool -ov`): server keys, admin passwords, test accounts | |
| R3 | Device / app attestation if trust depends on the client | Code: `DCAppAttestService`; otherwise is it listed as a residual risk? | |
| R4 | Faked GPS / sensors considered | Simulator `Features → Location → Custom Location`: does the app accept any position? Is it listed as a residual risk? | |

## 8. MASVS-PRIVACY: user privacy

| # | Check | How to test | Result |
|---|---|---|---|
| V1 | Only the data needed is collected (minimization) | Compare what the app sends (proxy / code) with its stated purpose | |
| V2 | User informed and asked before personal data is used | First launch: consent / info screen before camera, location, etc.? | |
| V3 | Retention period defined and applied | Code: is old data really deleted? Docs: is a period stated? | |
| V4 | User can see, export or delete their data | Try it in the app, or find the procedure in the docs | |
| V5 | No tracking or third-party SDKs sending data out | `otool -L`, `Package.resolved`; proxy: any traffic to analytics / ad domains | |
| V6 | Privacy manifest (`PrivacyInfo.xcprivacy`) present and correct | Open it; compare with the APIs used (`UserDefaults`, file timestamps…) | |
