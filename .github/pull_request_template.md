## What changed


## Why


## Requirement and threat (slide 10)

<!-- Specify before you generate: which requirement does this meet, and which threat (STRIDE) does it stop? -->


## Attacks tried

<!-- How you tried to break it, and what happened. Example: "sent the same scan twice: refused, replayedNonce". -->


## Checklist

- [ ] Another team member reviewed and approved this pull request
- [ ] Security or crypto code has unit tests, and `cd Core && swift test` passes
- [ ] No secrets in the code, the commits or the AI prompts
- [ ] No new dependency, or it was checked (source, maintainer, license, known vulnerabilities)
- [ ] If AI was used, it is logged in `PROMPT_LOG.md`

## AI pitfalls checked (slide 9)

- [ ] No hard-coded secrets (keys, passwords, tokens)
- [ ] No obsolete crypto: no MD5, no ECB, no fixed IV or reused nonce, no non-cryptographic randomness
- [ ] No made-up dependency or API: every package and API used exists and was checked in Apple's documentation
- [ ] No unvalidated input: everything from the network or a QR code is checked (size, format, version, ranges)
- [ ] No chatty logs: no keys, secrets, QR code contents, GPS positions or names in logs or `print()`
- [ ] No false confidence: "it compiles" is not "it's secure"; the attacks are tested, and each new check was removed once to see a test fail
