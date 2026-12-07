# Cross-audit report: <app name>

Copy this file to `docs/audit/report-<group>.md` and fill it in. Delete the help text in _italics_.

| | |
|---|---|
| Audited app | _name, bundle ID_ |
| Audited group | _names_ |
| Auditors | _our names_ |
| Commit / tag audited | _e.g. `j4-audit` @ `abc1234`_ |
| Build tested on | _device + iOS version, or Simulator + Xcode version_ |
| Audit dates | _from – to_ |
| Reference | OWASP MASVS v2, checklist in [`checklist.md`](checklist.md) |

## 1. Summary

_3 to 5 sentences: overall level, the most serious problems, what is done well._

| Severity | Count |
|---|---|
| Critical | |
| High | |
| Medium | |
| Low | |
| Info | |

## 2. Scope and method

- In scope: _the app(s), the network link, the docs given_
- Out of scope: _what we did not test, and why_
- Method: code review + tests on _device / Simulator_, tools: _list_
- Limits: _no jailbroken device, time spent, parts we couldn't build…_

## 3. Severity scale

| Severity | Meaning |
|---|---|
| Critical | Breaks the app's main security promise with little effort (e.g. fake a round, read all users' data, key extraction) |
| High | Serious impact but needs some conditions (physical access, same Wi-Fi, a specific moment) |
| Medium | Weakens a protection, or a serious problem that is hard to exploit |
| Low | Small impact, defense in depth, bad practice without a clear attack |
| Info | Remark or good practice, no direct risk |

## 4. Results per MASVS domain

| Domain | Checks passed / done | Findings |
|---|---|---|
| MASVS-STORAGE | _x / y_ | _F-01, …_ |
| MASVS-CRYPTO | | |
| MASVS-AUTH | | |
| MASVS-NETWORK | | |
| MASVS-PLATFORM | | |
| MASVS-CODE | | |
| MASVS-RESILIENCE | | |
| MASVS-PRIVACY | | |

## 5. Findings

_One block per finding, most severe first. Number them F-01, F-02…_

### F-01: _short title (what is wrong, not the fix)_

| | |
|---|---|
| Domain | _MASVS-…_ (check _S1_ in the checklist) |
| Severity | _Critical / High / Medium / Low / Info_ |
| Where | _file:line, screen, or message_ |
| Status | _Open / Fixed in `<commit>` / Accepted risk_ |

**Description**

_What is wrong and why it matters, in 2 or 3 sentences. Link to the STRIDE threat if it helps._

**Steps to reproduce**

1. _…_
2. _…_
3. _…_

**Expected:** _what should happen._
**Observed:** _what happens. Add a screenshot, a log extract or a command output._

**Impact**

_What an attacker gains, and what they need (access, position, time)._

**Recommended fix**

_Concrete fix: API, setting or code change. Add a short code example if it helps, and a test that
would prove the fix._

**Re-test after fix** _(filled in after the other group fixes it)_

_Date, commit, result._

---

## 6. Good points

_What the group did well: fair and useful for the grade too._

- _…_

## 7. Conclusion

_Overall opinion and the 3 fixes to do first._
