# J4: cross-audit (OWASP MASVS)

We audit another group's app, and they audit ours. Graded deliverable (slide 20): the audit report,
and the fixes we make after receiving theirs.

## Partner group

| | |
|---|---|
| Partner group | _to fill in_ |
| Their app | _to fill in_ |
| Their repo | _to fill in_ |
| Contact on their side | _to fill in_ |
| Contact on our side | _to fill in_ |

## Dates

| Step | Date |
|---|---|
| Access exchanged (repo + build) | _to fill in_ |
| Audit of their app | _to fill in_ |
| Reports sent to each other | _to fill in_ |
| Fixes on our side, re-test | _to fill in_ |
| Hand-in | _to fill in_ |

## Access

What each group gives the other, before the audit starts:

- read access to the GitHub repo (add the auditors as collaborators, read role), at a tagged commit: `j4-audit`
- how to build and run: Xcode version, minimum iOS, bundle ID, any setup step (pairing, test accounts)
- test data only: no real names, no real positions, no real keys
- a short scope note: what is in scope, what is known and out of scope

Rules for both sides: test only the app and devices we were given, no attack on the school network,
findings stay private between the two groups and the teacher until fixed.

## Files

- [`checklist.md`](checklist.md): what we check, per MASVS domain, and how
- [`report-template.md`](report-template.md): the report we hand in, one block per finding
