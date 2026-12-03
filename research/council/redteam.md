# Security Council: Red Team (ethical hacker) review of IDEAS_BEYOND_THE_BOX.md

Date: 2026-12-03. Scope: `research/IDEAS_BEYOND_THE_BOX.md` against `mobile/` (Flutter + Kotlin), `backend/` (FastAPI). Defensive only: weaknesses and fixes, no exploit code. Nothing was run on a device; every "Verified" below means I read the cited code, not that I executed it.

Mutation testing: not applicable. Nothing in this list is built, so there is no code to mutate and I report no score. (C6 would be the place to apply it once the evaluator work starts.)

Adversary cast used for STRIDE: **T** thief with the locked phone, **P** stalker/partner who knows the PIN or shares the home, **R** rogue app on the phone (may hold Notification Access, Accessibility or screen-capture consent), **B** curious borrower of the unlocked phone, **H** hostile data source (a feed or pack that lies), **A** anyone holding the shared aggregates, **S** the server operator or anyone with the proxy/host logs.

---

## 1. Findings in the code that exist today (verified)

These matter more than any new idea, because several ideas build on them or would mask them.

| # | Finding | Evidence | Who gains |
|---|---|---|---|
| E1 | The ongoing "Move by 8:00 am" notification and the urgent alarms are `NotificationVisibility.public`, and the body carries the street name (`'${seg.displayName}: ...'`). The lock screen shows where the car is to anyone who looks at the phone. | `lib/core/notifications/alarm_scheduler.dart` lines 189 and 307; text built in `lib/core/session/session_controller.dart` ~920. Note `CarStopNotifier.kt` correctly uses `VISIBILITY_PRIVATE`, so the app already knows the right pattern. | T, P, B, passers-by |
| E2 | Even `PRIVATE` would not stop a rogue app with Notification Access from reading the full text. Visibility only governs the lock screen. Street name in any notification is readable by stalkerware. | Android notification model (not app-specific); consequence for E1. Not tested. | R, P |
| E3 | The parked-car session (lat, lng, street title, deadline) is persisted in plain `SharedPreferences` (`curbwatch_auto`) for the whole session, and mirrored to a home-screen widget that prints "Parked: <street>". No TTL on the session (only the curb list has one). | `auto/AutomotiveState.kt` lines 62-69, 122-143, 169; `CurbWidgetProvider.kt` + `WidgetModel.kt`; manifest `allowBackup="false"` and extraction rules limit backup only. Widget category is `home_screen` only (no lock-screen widget): good. | B, R with root, T with a forensic image |
| E4 | `PhotoVault` encrypts photos, but its own comment admits the SQLite text (plates, OCR text, `data['geo']` lat/lng of each photo) was the unencrypted part. Section 0 of the idea doc says "The user database is encrypted". The code now uses SQLCipher, but the SECURITY_FOLLOWUPS file says the device round trip was never run, and a `plaintextFallback` mode exists (keystore down and file still plain). The status line is a one-time `statusMessage`. | `pubspec.yaml` line 21; `local_curb_db.dart` 109-111; `user_db_crypto.dart` 165, 230; `backend/SECURITY_FOLLOWUPS.md` "NOT done / NOT verified". The photo key uses flutter_secure_storage with `encryptedSharedPreferences: true`: software-wrapped by a Keystore master key, not user-auth bound, StrongBox not requested. | T, R |
| E5 | The idea doc's framing "only anonymous k>=5 aggregates ever leave the phone" is not what the code does. Opt-in plate watch sends the plate and state in a query string to `data.cityofnewyork.us` every ~12 h from a WorkManager isolate; destination text goes to `geosearch.planninglabs.nyc`; `reservation_links.dart` puts 6-decimal lat/lng into a SpotHero/ParkWhiz URL; tiles go to `tiles.openfreemap.org`. All are consented or user-initiated and listed in the privacy policy, but the rule as written in the idea doc line 3 is false and C1 must display them. | `core/sync/nyc_open_data.dart` 114-125; `geosearch.dart` 55-60; `reservation_links.dart` 14-19; `tools/verify_all.sh` line 77 (allow-list regex, which is the existing partial "gate" C1 describes as missing); `tools/audit/host_exceptions.txt`. | S/hosts, network observers |
| E6 | `GET /v1/pulse/departures?segment_id=X` returns an exact count for the last 5-60 minutes with **no k floor and no noise**. `POST` increments it live at the moment the opted-in user ends a session. On a quiet block (a home street) a count going 0 to 1 is "the one opted-in person just left". `GET /v1/reports` returns confirmed at 3 and a `pending` count of 1-2. Only the admin "flagged" feed enforces k>=5. | `backend/api/main.py` 485-520, 628-641; `FLAGGED_MIN_REPORTERS` at line 51; SECURITY_FOLLOWUPS section C admits it. | P, A |
| E7 | The report path sends the **raw, install-lifetime `install_id`** in every body, and `POST /v1/installs` binds it to an IP. Server-side salted hashing protects a leaked table, not the operator or proxy logs: (IP, install id, segment, time) is visible at ingestion. Daily rotation was deliberately not built. | `curbwatch_api.dart` `postReportOutcome`; `report_guard.py` docstring and `reporter_hash`; SECURITY_FOLLOWUPS "Daily reporter-id rotation". | S, anyone with host logs |
| E8 | `CurbWatchCarAppService` is exported (required) and in release trusts `hosts_allowlist_sample`; the debug branch uses `ALLOW_ALL_HOSTS_VALIDATOR` when `FLAG_DEBUGGABLE` is set. The owner sideloads APKs, so a debuggable build that gets installed has no host validation. I did not inspect the contents of the sample allow-list. | `auto/CurbWatchCarAppService.kt` 18-26. Release `build.gradle` has `minifyEnabled true`; I did not find `debuggable true`. | R (a spoofed car host) |
| E9 | Manifest exports today: `MainActivity` (launcher, needed), alias `ViewPermissionUsageActivity` (guarded by `START_VIEW_PERMISSION_USAGE`: good), the car service. All receivers are `exported=false`. There is **no** VIEW/BROWSABLE filter and no app-links/uni-links package in `pubspec.yaml`, so D1 starts from a clean baseline. | `AndroidManifest.xml`; `pubspec.yaml`. | baseline |
| E10 | `ActivityTransitionReceiver` PendingIntent is `FLAG_MUTABLE` (needed by the API) with an explicit component and private action: acceptable, but it is the one mutable PendingIntent, so D1-D3 must not copy the pattern. | `ActivityTransitionReceiver.kt` 94. | R |

---

## 2. Per-idea review

Verdicts: keep / change / drop / defer. "Verified" = I checked the code or backend that the objection rests on; "Not verified" = reasoning about Android or protocol behaviour I did not test.

### C4 Verdict receipts  -- **CHANGE (do not build as written)**
- STRIDE: Tampering (self-signing), Repudiation (it is the point), Information disclosure (largest new location log), Denial of erasure.
- Strongest objection: the signing key is on the same phone and controlled by the person the receipt serves, so "tamper-evident" holds only against accidental edits. The owner can rebuild the whole chain with a new key; a third party cannot tell. Meanwhile the design creates a precise, signed, hash-chained, append-only log of (time, position, accuracy, side, verdict) that is **by design hard to delete**, and C4 says the dispute packet includes it, and packets are shared as plain PDFs (`dispute_exporter.dart` 146; `DataWiper.tempPatterns`). A partner or borrower who gets into the app, or any forensic copy, gets a cleaner trail than the current `sessions` table. Also the idea doc admits it is "not legal proof".
- Fix: (1) Make the receipt a **per-session** object, not a global chain: key it to the session id, store it inside the encrypted `sessions`/`vault` row, and let deleting a session delete its receipt. (2) Delete means delete: use a per-epoch encryption key for the chain (destroy the key to shred) and a tombstone-and-relink rule so one record can be removed without invalidating the rest. (3) Round position in the packet to the block-face segment id plus time to the minute; keep exact fix local. (4) Add a default-on "do not record" for places the user marks sensitive. (5) State in UI copy that the signature proves "this phone wrote it", not "a third party saw it". (6) If a real timestamp anchor is ever wanted, an external time stamp leaks timing and hash; defer.
- Verified: dispute export is plain share; temp-file sweep list is fixed; wipe deletes rows and photo key. Not verified: how a court or hearing officer would treat it (out of scope).

### C3 Vault lock + hardware key  -- **CHANGE**
- STRIDE: Elevation of privilege and Information disclosure (false assurance), Denial of service (self-lockout).
- Strongest objection: it locks the vault but the same sensitive fact (where the car is, and the plate) also lives in the lock-screen notification (E1), the home-screen widget and the plain `curbwatch_auto` prefs (E3), the Android Auto handoff, and `data['geo']` per photo. A user who sees "vault locked" will assume the app is private. Second: if the DB key becomes auth-bound, the WorkManager plate-watch isolate (`plate_watch.dart`, `openExistingUserDb`) cannot open the DB while the phone is locked, which silently kills the background feature; and a key invalidated on new-biometric enrolment turns "partner adds a fingerprint" into total data loss (or, if not invalidated, into access). Third: unlocking via the device credential fallback means a partner who knows the PIN passes the "lock".
- Fix: ship C3 only together with E1-E3 fixes (private/generic notification text, widget shows "Parked, tap to open" with street gated, session moved out of plain prefs or encrypted). Split keys: a background key for plate-watch that holds only the saved plate and the seen list, and a foreground vault key for photos and tickets. Decide explicitly on enrolment invalidation and write the lost-biometrics story the doc already asks for. Make a separate in-app PIN optional so the system PIN is not the only barrier (P adversary). Re-lock on background after a short timeout and clear the image cache on lock (`photo_vault.dart` comment admits plaintext in memory and the image cache).
- Verified: E1-E4. Not verified: Samsung Knox Vault/StrongBox behaviour on the Fold 5, `flutter_secure_storage` support for per-use auth keys.

### C8 Anonymous contribution design  -- **DEFER, and fix the live endpoints first**
- STRIDE: Information disclosure (linkage, timing, small-k), Spoofing (Sybil), Tampering (poisoning), DoS.
- Strongest objection: the "design" is aimed at a future system while the shipped one already fails the properties C8 lists (E6, E7). Attacks to design against:
  - **Small-k / differencing**: exact counts are public; polling before and after one device's contribution isolates it. A k>=5 floor on *display* does not help if raw counts for every epoch are readable, because count(t2) - count(t1) reveals single contributions. Use a floor on the *change*, coarse buckets, release delay, and noise.
  - **Timing**: a live POST at departure time is a timestamp that the proxy sees. C8's random delay is right; it must be larger than the bucket (hours, not seconds) or the batch must be released on a fixed daily schedule.
  - **Linkage**: per-epoch random identifiers do not help if IP and install token travel with them. The token mechanism today binds a stable id (E7). Blind-signed tokens are the right direction, but only with epoch-limited tokens and no stable id sent at registration.
  - **Quasi-identifiers**: a segment id plus hour plus kind is identifying on a low-traffic block; a segment with one resident who uses the app is a person. k must be measured over distinct *installs in the segment*, not over rows, and sparse segments should be merged to a larger cell or never reported.
  - **Sybil/poisoning**: attestation is a fail-closed placeholder (`verify_attestation`), so fake installs inflate "confirmed" counts; with k=3 on the public path, three fabricated installs fake a hazard or hide one. Raise public confirm to >=5 and weight by distinct networks.
  - **Randomised response** on a categorical report with a few kinds and a daily cap of 20 reports per install leaks the true kind by averaging if the same user reports repeatedly; budget per install per epoch.
- Fix order: (a) put a floor, coarse window and delay on `GET /v1/pulse/departures` and `GET /v1/reports` now (hide `pending`); (b) implement the daily reporter id rotation from SECURITY_FOLLOWUPS B3 or drop the install id from the wire; (c) only then design C8 proper. If there is no backend yes/no yet, keep this deferred and keep departures off by default (verified off by default in release notes and policy).
- Verified: E6, E7, k constants. Not verified: Fly/Render proxy log retention (an ops fact).

### C9 Transparency log  -- **CHANGE**
- STRIDE: Spoofing/Tampering (key compromise), Information disclosure (the log itself).
- Strongest objection: if it is signed with the same Ed25519 key that signs the pack manifest and the overrides (the doc says "blocked: manifest signing key"), one stolen key forges a malicious pack **and** the log that vouches for it, so the log adds no independent assurance. A published list of "every aggregate dataset released" also tells an adversary exactly when each aggregate changed, which helps the differencing attack above.
- Fix: separate log key kept offline, each entry hash-chained to the previous one, publish the head in a second place (release notes, repo tag) so rewriting history is detectable, include key-rotation entries, and publish aggregate *schemas and release dates*, not per-release raw counts. The app should only trust a build hash it can verify against the pinned key, not fetch the log at run time without a size and freshness bound (existing `FreshnessGuard` is a good model).
- Verified: pinned-key verification and serial/valid_until floor exist (`freshness_guard.dart`, `manifest_signature.dart`). Not verified: key rotation procedure (`CURBWATCH_MANIFEST_PUBKEYS` plural is mentioned in the Gradle gate; no rotation doc read).

### D1 Zero-permission auto-park (deep link, NFC, routine)  -- **CHANGE**
- STRIDE: Spoofing (any app, web page or NFC tag can fire the same intent), Tampering (overwrite the real parked spot), Repudiation, DoS (alarm spam).
- Strongest objection: a custom scheme `bronxcurbwatch://park` is not verifiable. Any installed app, any web page the browser will hand off, any QR or NFC tag can start it, and another app can register the same scheme and intercept. App Links need an https domain and an assetlinks file, which the zero-server stance does not have. If the handler pins "here" using the one-time position, a malicious trigger can replace the user's real car location with a wrong one right before a tow, or start a session that arms alarms.
- Fix: the intent carries **no parameters** and only opens a confirmation screen ("Park here? Yes/No") that uses a fresh in-foreground fix; never auto-commit from an intent; never overwrite an active session without confirmation; ignore any extras, URI query or path; rate-limit to one prompt per minute. Mark the filter `BROWSABLE` only if the web path is wanted (it is not; omit it so web pages cannot trigger it). For NFC, write a tag that only opens the app, not the park action. Keep activity `exported` only as far as needed and use `android:permission` where an in-house caller allows it. Add the C7 test before the filter ships.
- Verified: no current VIEW filter (E9); existing prompt-and-tap pattern in `SessionController.resolvePendingCarStop` (`pending_car_stop_v1`, 3-minute freshness, 30-minute drop) is the model to copy. Not verified: what Samsung Modes and Routines can actually launch (Open app vs an intent URI); do not assume routines can pass a URI.

### D2 Quick Settings tile and shortcuts  -- **CHANGE**
- STRIDE: Information disclosure (answer on a locked phone), Spoofing (shortcut intents).
- Strongest objection: a tile is reachable from the lock-screen shade; "Where's my car" must not reveal the street to a thief. A `TileService` must be protected by `BIND_QUICK_SETTINGS_TILE`, and any action should call the unlock-and-run path for anything that discloses a location. Static shortcuts are launcher-only (not reachable while locked), but their intents share D1's spoofing problem.
- Fix: tile text generic when the device is locked ("Car parked"), detail only after unlock; "I parked here" routes through the same confirmation as D1; shortcut intents are explicit-component, no extras. Not verified: Samsung One UI lock-screen behaviour.

### D3 Voice (Assistant/Bixby "where did I park")  -- **CHANGE**
- STRIDE: Information disclosure (spoken aloud, or answered on lock screen), Spoofing (anyone nearby can ask).
- Strongest objection: a voice answer to anyone in earshot or on a locked phone discloses the car location; voice match is not authentication.
- Fix: answer only when the phone is unlocked, or answer with "Open the app" when locked; never speak the street unless the user enabled it. Same intent hygiene as D1. Not verified: App Actions availability and permission model on the Fold.

### D4 Share to a passenger or valet  -- **KEEP with changes**
- STRIDE: Information disclosure (precise position leaves the phone, to a channel the app cannot control), Tampering (a recipient edits the link), DoS (none), residue.
- Strongest objection: a text with a position link is a stalker's dream if sent to the wrong person or if the thread is later seen; the sheet also keeps recent-target history and the text sits in clipboards and message backups that the app cannot delete. The printable valet card is a new plain-text file: `DataWiper.tempPatterns` is a fixed list (`dispute_*.pdf`, `curbwatch_vault.csv`, export zip, OCR, picker copies), so a valet PDF would **survive "Delete all my data"** unless its name pattern is added. The valet also needs to see only the move-by time, not the plate or home.
- Fix: share block-face street and time only by default (no coordinates, no plate); full position is a second explicit tap with a visible preview; the link expires in its own text ("until 6 pm"); add the valet file pattern to `tempPatterns` and the launch sweep in the same change (and a test); do not put the plate on the card unless the person types it. Verified: wipe pattern list. Not verified: share-sheet history behaviour.

### A1 Arrive-and-park  -- **CHANGE (design rule: nothing persists)**
- STRIDE: Information disclosure (it concentrates where you will be and for how long), Tampering (rank manipulation by a hostile feed).
- Strongest objection: A1 turns a destination plus a stay duration into a plan record. Three leaks: (1) the destination text goes to `geosearch.planninglabs.nyc` (verified), so every address you type, a friend's home, a clinic, a court, reaches a city host with your IP; A1 makes that the main flow; (2) if A1 stores recent destinations, "stay 2 h" and the chosen curb, the phone holds a prediction of when the home is empty and where the owner will be, readable by B, P and R; (3) Android Auto and the widget mirror curb lists and a session with coordinates (E3), so a plan could end up in plain prefs and on a car screen. A6 adds meter/price handoff links that put 6-decimal coordinates into SpotHero/ParkWhiz URLs (verified).
- Fix: destination and stay length live only in memory for the trip and are wiped at session end; no "recent destinations" list unless the user turns it on, and if on it lives in the encrypted DB with a visible clear button; use an on-device address index (the pack already holds street names) before falling back to the remote geocoder, and say so in the ledger; the remote call is consent-gated and shows what it sends; strip A6 links to a rounded coordinate or to a text address; add the new fields to `DataWiper`/`remainingUserRows` and to the Android Auto handoff exclusion. Rank list built from signed pack data only; ignore any per-block score from an unsigned feed (H adversary).
- Verified: E3, E5, geosearch behaviour. Not verified: A1's intended storage (unspecified in the doc).

### Section 8, item 4: Car as a sensor, with consent  -- **DROP (as stated), keep "never"**
- STRIDE: Information disclosure (continuous trajectory), Spoofing (a phone or head unit fabricates "closed block"), Tampering (data poisoning of closures that affects other users' safety).
- Strongest objection: speed and heading from the car channel is a **trajectory**. Even "local only", a local trajectory is exactly what P, R and a borrower want, and "consent" is a one-time toggle that stays on. If it ever uploads, small-k on a closure signal is easy to defeat. A false "closed block" signal can also push other drivers onto a legal-looking-but-wrong curb, which is a safety and money harm. The doc's own text calls it the most sensitive idea; I agree and would remove it from the menu rather than leave it as a "maybe".
- Fix if ever revisited: sample only a single boolean per trip, never store speed or heading, never upload, opt in per trip, and require corroboration from the signed city feed rather than from phones.

### C1 Network ledger  -- **KEEP with changes**
- STRIDE: Information disclosure (the ledger is itself a log), Repudiation (it is the control).
- Strongest objection: if the ledger stores URLs it will store the plate (`$where` query string in `nyc_open_data.dart`) and geocoder text in plain SQLite. Log host, purpose, byte count, time, never the path, query or body. Also the ledger must wrap `http.Client` for **all** code paths, including the WorkManager isolate and the Kotlin/Car side; the MapLibre tile fetcher is inside a native plugin and will bypass a Dart-level wrapper (not verified; likely).
- Fix: store only host, purpose enum, size and coarse time; cap size and age; include the opt-in hosts of E5; extend the existing `verify_all.sh` ALLOW regex gate into the test the doc proposes (it already exists in partial form, so say so); keep the ledger inside the encrypted DB and include it in "Delete all my data".

### C2 Offline basemap  -- **KEEP**
- Removes the viewport leak to `tiles.openfreemap.org` (verified in host_exceptions). Risks: the downloaded file is a code-adjacent input parsed by a native renderer (PMTiles/MapLibre); verify a pinned SHA-256 and size before use exactly as packs are verified (`downloadPack` already does size + SHA-256 + signed manifest), and parse failures must fail closed to a blank map, not crash. Hosting under a repo release leaks only the IP at download.

### B1, B2 Film shoots, events, snow routes, flood zones  -- **KEEP**
- STRIDE: Tampering (H: a hostile or erroneous feed can hide or invent a restriction), Information disclosure (per-location queries).
- Strongest objection: fetching "permits near me" from the city per location reveals position; fetch citywide or by borough tile and filter on the phone. A bad row that **removes** a restriction is worse than one that adds. Fix: these feeds may only add caution, never relax a verdict (the same monotonicity C6 tests), must pass the signed pack/overrides path rather than a direct fetch to the app, and show "not checked" when stale. Not verified: dataset ids (the doc marks them verify).

### C5 Supply-chain gate  -- **KEEP**  (no new objection; pin Actions by hash, treat `.jks` and `key.properties` as secrets: `key.properties` is git-ignored, I confirmed the ignore line and did not read passwords).

### C6 Rules-engine hardening  -- **KEEP**  (property tests are good). Add: a test that any feed value (overrides, closures, permits) can only move a verdict toward more cautious, and a fuzz test of the sign-text parser with hostile strings (H adversary).

### C7 Exported-component audit test  -- **KEEP, build before D1-D3, not after**
Recommended order in the doc puts D1, D2 in Wave A with C7; make C7 land first so the test exists when the first new filter does. Test should also fail on a new mutable PendingIntent (E10), a new `BROWSABLE` filter, and any new `TileService`/shortcut without a permission note.

### C10, C11, A2-A9, B3-B5, E1-E6, F1-F5  -- **KEEP** (low privacy impact), with notes:
- A7 (lock-screen countdown): same as E1/E2. Generic text, no street, unless the user opts in.
- A9 (sign scanner): confirm ML Kit has no network call (doc marks it open); a photographed sign also carries EXIF location and is stored with `data['geo']`.
- B5 and F4 (photo then 311 prefill): the prefill must not attach the photo or the exact position by default.
- F2 (Local Knowledge Layer): same C8 problems; "k>=5 matching notes" is not enough when notes carry free text. Keep deferred; free text is an abuse and doxxing channel (the backend deliberately accepts no free text today).
- F1 (open export): exports only parsed public rules, so low privacy risk; guard against including any user-origin report counts. Licence check stays.
- E3 (DeX, keyboard): a desktop-class window is easier to screen-record and screenshot; keep `ScreenSecurity` on the same screens.
- Section 8 items 1 and 2: item 1 (federated sign checks) is C8 plus image-derived bits, keep as research; item 2 (private availability model) is fine only if it stays encrypted and is wiped; items 3 and 5 are fine.

---

## 3. Missing threats (not in the idea list)

1. **Lock-screen leaks** (E1, E2): public notifications with street name; notification-listener stalkerware.
2. **Plaintext parked location outside the vault** (E3): prefs file, widget, car handoff. C3 does not cover these.
3. **Idea doc inaccuracy** (E5): "only anonymous aggregates ever leave the phone" is false; the plate and typed destination do leave (consented). Correct the sentence and show these in C1, otherwise the ledger will contradict the stated promise on day one.
4. **Live aggregate endpoints have no small-k floor** (E6).
5. **Stable install id on the wire and in logs** (E7).
6. **Intent spoofing and scheme hijack** for every D-item; also **clipboard**: any "copy position" feature in D4 puts a location on the shared clipboard.
7. **Rogue screen capture / accessibility**: `FLAG_SECURE` is applied to the vault, 311 tracker and plate sheet only (`secure_screen.dart`, SECURITY_FOLLOWUPS); the main map showing the parked pin and the A1 destination screen are not protected. Add them, at least when a session is active.
8. **Residue after wipe** from every new file the ideas add: valet card (D4), receipts (C4), ledger (C1), cached tiles or basemap (C2). `DataWiper.tempPatterns` is an explicit allow-list; new artifacts silently survive unless added. Add a test that scans the app's file and cache directories after wipe and fails on any unknown file.
9. **Poisoned or downgraded data** (H): a feed that removes a restriction, or a replayed old manifest (the app already pins serials; keep that gate for every new feed, B1 and B2 included).
10. **Debuggable or sideloaded build with `ALLOW_ALL_HOSTS_VALIDATOR`** (E8): add a release check that the shipped APK is not debuggable.
11. **Backups outside the Android backup flag**: `allowBackup=false` is good; Samsung Smart Switch/transfer is covered by `device-transfer` exclusions for databases and prefs only; photos in `getApplicationSupportDirectory()/vault` are ciphertext, but verify the file-domain rules (the extraction rules list only `sharedpref` and `database`, not `file`; the vault files are not excluded from transfer, though they are encrypted and the key is in the Keystore, which does not transfer). Not verified on device.
12. **Plate in a query string** goes to the city and may be in their web logs; unavoidable for the opt-in feature, so the consent text must say "the city can see this request".
13. **Data lifetime** of crash log shares: `crash_log.dart` scrubs URLs; confirm it also scrubs coordinates and street names before the user shares it (the doc claims coordinates are scrubbed; I read only the entry point).

---

## 4. Ranking of the ten first-build items by privacy downside (worst first)

1. **C4 Verdict receipts (rank 4 in the doc)**: the only item that creates a new, durable, precise, signed and chained location log designed to resist deletion and be handed to third parties. Irreversible if built wrong. Fix before any code (per-session, shreddable, rounded in packets).
2. **A1 Arrive-and-park (rank 1)**: concentrates future location intent and stay length; typed destinations go to a remote geocoder (verified); easy to leak through the car handoff, widget and a "recent destinations" list. Fixable by the "nothing persists" rule and an on-device address index.
3. **D1 Zero-permission auto-park (rank 2)**: not a confidentiality leak but the worst integrity and spoofing surface (new exported entry points, unverifiable scheme, can overwrite the real parked spot). Fixable cheaply with confirm-only handling plus C7.
4. **C3 Vault lock (rank 8)**: no new data, but false assurance while E1-E3 leak the same facts, plus self-lockout and background-feature breakage.
5. **C1 Network ledger (rank 3)**: a log of requests; harmless if it stores hosts and sizes only, harmful if it stores URLs (plates).
6. **B1/B2 (rank 5)**: low if fetched citywide and kept add-only.
7. **A2/A3 (rank 7)**: pure local rules; low.
8. **E1-E4 (rank 9)**: low (screen-capture surface on DeX).
9. **F1 (rank 10)**: low.
10. **C6 (rank 6)**: none (tests only).

C2 (offline basemap) is a net privacy gain and would sit below all of these.

## 5. Top 5 actions, in order

1. Fix E1/E2 now: stop putting the street in public notifications; `PRIVATE` plus a generic public version, street only when the user opts in. (Verified, small change, large effect.)
2. Add a floor, coarse window and delay to the pulse and reports GET endpoints, hide `pending`, then either rotate or drop the install id from the wire (E6, E7).
3. Redesign C4 as per-session, shreddable and rounded before it is built; rewrite A1 with a no-persistence rule and an on-device address index.
4. Land C7 before D1-D3; make D1/D2/D3 confirm-only, parameter-free and generic when locked; add valet/receipt/ledger files to the wipe list with a residue-scan test.
5. Correct the doc's privacy claims (database encrypted but device round trip unrun; plate and destination do leave the phone with consent) and treat the car-as-sensor idea as dropped.
