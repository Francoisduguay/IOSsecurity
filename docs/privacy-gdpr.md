# Privacy and GDPR

QR Rounds records where a guard was, and when. That is personal data about an employee, and a
position is sensitive: it can show someone's habits, pauses and movements. The teacher's brief asks
for consent and minimal data for location (slides 6 and 19). This document says what we collect, why,
where it lives, how long we keep it, who sees it, and what the guards can ask for.

Main source: the CNIL's guidance on geolocating employees
(<https://www.cnil.fr/fr/la-geolocalisation-des-vehicules-des-salaries>), which applies by analogy to
a phone carried during a patrol.

## 1. Who is responsible

| Role | Who (in a real deployment) |
|---|---|
| Controller | The security company that employs the guards and runs the station |
| Processor | None: no cloud, no third-party service. Data stays on the guard's iPhone and the station Mac |
| Contact for the guards | The company's DPO, or the person named on the consent screen |

## 2. What we collect, and why

Rule: we only collect what is needed to prove that a round was done. No continuous tracking.

| Data | When it is collected | Why we need it | Where it goes |
|---|---|---|---|
| Guard's name (or ID) | At pairing, typed on the station | To know whose round it is in the log | Station only |
| Guard's phone public key | At pairing | To check that a scan really comes from that guard's phone | Station only |
| Checkpoint scanned | At each scan | The point of the app: which checkpoint was visited | Signed scan report → station |
| Scan time | At each scan | To prove when the checkpoint was visited, and to refuse replays (±120 s) | Signed scan report → station |
| GPS position (latitude, longitude, accuracy) | **Once per scan**, at the moment of the scan, never in between | To check the guard was really near the checkpoint (zone check), so a photo of a QR code scanned elsewhere is refused | Signed scan report → station |
| Nonce, counter, challenge | At each scan | Anti-replay only. Not linked to the person beyond the scan | Signed scan report → station |
| Result of the check (accepted / refused + reason) | At each scan | Supervision and alerts during the round | Station round log |

What we **don't** collect:

- No position outside a scan: the app uses "While Using the App" location only, and has no background mode.
- No position outside working hours: the app only reads GPS when the guard presses "Scan checkpoint" during a round.
- No photos: the camera is only used to read the QR code, no image is saved.
- No Face ID data: Face ID runs inside iOS. The app only gets "yes" or "no", never a face or a template.
- No contacts, no advertising ID, no analytics, no crash reporter sending data out.
- No names, positions or QR contents in system logs (`os.Logger` values are marked private).

### Minimization options we keep in mind

- The station could keep only "inside the zone, at X m" instead of the raw coordinates once the scan
  is checked. We keep the raw position for now because the signed bytes are our proof against
  "I never did that round" (the signature only stays valid on the exact bytes). See the retention below.
- Checkpoints without a zone don't need a GPS reading at all.

## 3. Legal basis

| Purpose | Legal basis (GDPR art. 6) |
|---|---|
| Proving the rounds were done (contract with the client site, safety of the site) | Legitimate interest of the employer (art. 6(1)(f)) |
| Refusing fake or replayed scans | Legitimate interest (security of the system) |

Note on consent: between an employer and an employee, consent is rarely "free" in the GDPR sense,
because the employee can't really say no. So the legal basis is legitimate interest, and the consent
screen below is above all **clear information** (GDPR art. 13) plus the iOS permission request. It is
still what the teacher means by consent: the guard sees what is collected and why before the first
GPS reading, and iOS lets them refuse.

What the CNIL also asks from the employer (outside the app):

- Inform the staff representatives (CSE) before the system is used.
- Write the processing in the record of processing activities (art. 30).
- Do a DPIA (art. 35): systematic monitoring of employees is on the CNIL list of processing that needs one.
- Don't use the position to check working time when another means exists, and don't use it to monitor
  speed or pauses.

## 4. Where the data is stored

| Place | What | Protection |
|---|---|---|
| Guard's iPhone | Signing key (Secure Enclave, never leaves the chip); station public key; the scan being sent | Keychain "this device only", Face ID for each signature, files with "Complete" data protection |
| In transit | Signed scan reports | Encrypted and authenticated channel (ECDH P-256 + HKDF → AES-GCM) over the local Wi-Fi, never through the internet |
| Station Mac | Paired guards, checkpoints, round log with the signed scans | One backup file encrypted with AES-256-GCM, key in the Keychain (this device only) |

No server, no cloud, no copy sent anywhere else. The phone doesn't keep a history of the rounds once
the scan is accepted.

## 5. How long we keep it

| Data | Retention | Why |
|---|---|---|
| Round log entries (time, checkpoint, guard, result, GPS position, signed bytes) | **60 days**, then deleted automatically by the station | The CNIL's reference for location data of employees is 2 months. Long enough for a supervisor or a client to question a round |
| An entry linked to a dispute or an incident | Until the dispute is closed (exported by the supervisor, outside the app) | Evidence |
| Paired guard (name + public key) | Until the guard is unpaired or leaves the company | Needed to check their scans |
| Anti-replay state (last counter, recent nonces) | Nonces: a few minutes. Counter: as long as the pairing | Security only |

For the station code: the retention constant is **60 days** (`retentionDays = 60`).

## 6. Who can see it

| Who | What they see |
|---|---|
| The supervisor at the station | The live round log: guards, checkpoints, times, results. The position only when they open an entry |
| The guard | Their own scans and the result (accepted / refused) on their phone |
| The client site, the police, a court | Only an export of the entries concerned, on a legal request or in a dispute |
| Anyone else (other guards, IT, us as developers) | Nothing |

## 7. Consent screen (before the first GPS reading)

Shown once, at the first scan, before iOS asks for location. The guard must press "I understand,
continue" before the system pop-up appears. The same text stays available in Settings → Privacy in the app.
The app is used by French guards, so the French text is the one shown; the English one is for the dossier.

### Français (affiché dans l'app)

> **Votre position pendant les rondes**
>
> Pour prouver qu'une ronde a bien été faite, QR Rounds enregistre, **à chaque scan d'un point de contrôle
> et uniquement à ce moment-là** :
>
> - le point de contrôle scanné et l'heure du scan ;
> - votre position GPS à cet instant.
>
> Votre position **n'est jamais suivie en continu**, ni en dehors d'un scan, ni en dehors de vos heures de travail.
> L'app ne fonctionne pas en arrière-plan.
>
> Ces données sont envoyées, chiffrées, au poste de supervision (le Mac de votre superviseur) par le
> Wi-Fi du site. Elles ne vont sur aucun serveur Internet. Seul votre superviseur les voit.
> Elles sont effacées automatiquement après **60 jours**, sauf en cas de litige sur une ronde.
>
> Pourquoi : prouver le passage aux points de contrôle (intérêt légitime de l'employeur) et refuser les
> faux scans. Votre position ne sert pas à contrôler vos pauses, votre vitesse ou votre temps de travail.
>
> Vos droits : accès, rectification, effacement, limitation et opposition. Contact : [nom / e-mail du DPO].
> Vous pouvez aussi saisir la CNIL (cnil.fr).
>
> Vous pourrez refuser l'accès à la position dans la fenêtre suivante. Dans ce cas, les points de
> contrôle sans zone restent utilisables ; ceux avec une zone seront refusés.
>
> [ J'ai compris, continuer ]   [ Pas maintenant ]

### English (for the dossier)

> **Your location during rounds**
>
> To prove a round was done, QR Rounds records, **at each checkpoint scan and only at that moment**:
>
> - the checkpoint scanned and the time of the scan;
> - your GPS position at that moment.
>
> Your position is **never tracked continuously**, not between scans and not outside your working hours.
> The app does not run in the background.
>
> This data is sent, encrypted, to the supervision station (your supervisor's Mac) over the site's Wi-Fi.
> It goes to no internet server. Only your supervisor sees it. It is deleted automatically after
> **60 days**, unless a round is disputed.
>
> Why: to prove checkpoint visits (the employer's legitimate interest) and to refuse fake scans. Your
> position is not used to check your breaks, your speed or your working time.
>
> Your rights: access, correction, deletion, restriction and objection. Contact: [DPO name / e-mail].
> You can also complain to the CNIL (cnil.fr).
>
> You can refuse location access in the next window. Checkpoints without a zone still work; checkpoints
> with a zone will be refused.
>
> [ I understand, continue ]   [ Not now ]

"Not now" closes the screen without asking iOS; the screen comes back at the next scan of a zoned checkpoint.

## 8. iOS permission texts (Info.plist)

Short, concrete, and each one says what for. Apple rejects vague texts, and so would a guard.

| Info.plist key | Français (shown) | English |
|---|---|---|
| `NSCameraUsageDescription` | « La caméra sert uniquement à lire le QR code du point de contrôle. Aucune photo n'est enregistrée. » | "The camera is only used to read the checkpoint QR code. No photo is saved." |
| `NSLocationWhenInUseUsageDescription` | « Votre position est lue une seule fois à chaque scan, pour prouver que vous êtes au point de contrôle. Jamais en continu. » | "Your position is read once per scan, to prove you are at the checkpoint. Never continuously." |
| `NSFaceIDUsageDescription` | « Face ID confirme que c'est bien vous qui signez chaque scan. Votre visage ne quitte pas l'iPhone. » | "Face ID confirms it's really you signing each scan. Your face never leaves the iPhone." |
| `NSLocalNetworkUsageDescription` | « Le réseau local sert à envoyer vos scans, chiffrés, au poste de supervision du site. » | "The local network is used to send your scans, encrypted, to the site's supervision station." |

Also in Info.plist: `NSBonjourServices` = `_qrrounds._tcp` (needed for the local network prompt).
No `NSLocationAlwaysAndWhenInUseUsageDescription` and no `UIBackgroundModes`: the app must not be able
to ask for them.

## 9. The guards' rights

Every guard can use these rights by asking the contact named on the consent screen. Answer within
one month (art. 12). The station must let the supervisor find, export and delete the entries of one guard.

| Right | What it means here | How we answer it |
|---|---|---|
| Information (art. 13) | Know what is collected, why, for how long, by whom | The consent screen (section 7), this document, the company's internal note |
| Access (art. 15) | Get a copy of their data | Export of the guard's round log entries from the station (times, checkpoints, results, positions) |
| Rectification (art. 16) | Correct wrong data | Name can be corrected at the station. A signed scan can't be changed (it would break the proof), but a comment can be added to the entry |
| Erasure (art. 17) | Have data deleted | Automatic after 60 days. Earlier on request when the data is no longer needed, except entries kept for a dispute |
| Restriction (art. 18) | Freeze data while a question is settled | The entry is marked "frozen": kept but not used |
| Objection (art. 21) | Object to the processing, for reasons linked to their situation | Possible because the basis is legitimate interest; the employer must weigh it and answer |
| Portability (art. 20) | Not applicable: only for consent or contract as the legal basis | The access export (art. 15) still gives the data in a readable format |
| No automated decision (art. 22) | A refused scan is never a sanction on its own | A human (the supervisor) checks any refused scan before any consequence for the guard |
| Complaint | Complain to the authority | CNIL, <https://www.cnil.fr/fr/plaintes> |

On the phone, the guard can also at any time:

- turn location off for the app in iOS Settings (zoned checkpoints will then be refused, and the supervisor sees why);
- unpair the phone, which deletes the app's keys and pending scans from the iPhone.

## 10. Checklist for the code

- [ ] Location asked "When In Use" only, at the first scan, after the consent screen
- [ ] One GPS reading per scan, then location updates stopped
- [ ] No background mode, no "Always" location key in Info.plist
- [ ] Permission texts exactly as in section 8
- [ ] Station deletes log entries older than 60 days, at launch and every day
- [ ] Export and delete of one guard's entries on the station
- [ ] No names, positions or QR contents in logs (`os.Logger`, private)
- [ ] App screen hidden in the app switcher (slide 19)

## References

- GDPR: <https://eur-lex.europa.eu/eli/reg/2016/679/oj>
- CNIL, geolocation of employees' vehicles: <https://www.cnil.fr/fr/la-geolocalisation-des-vehicules-des-salaries>
- CNIL, list of processing that needs a DPIA: <https://www.cnil.fr/fr/liste-des-traitements-pour-lesquels-une-aipd-est-requise>
- Apple, requesting access to protected resources: <https://developer.apple.com/documentation/uikit/requesting-access-to-protected-resources>
- Teacher's brief: slide 6 (GDPR: consent, minimized data), slide 19 (data protection)
