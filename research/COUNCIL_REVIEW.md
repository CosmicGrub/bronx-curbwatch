# Council review of the beyond-the-box ideas

Written 2026-12-03. The standing Security Council from the Network Trust Engine project (wireless, anti-phishing, red team, mobile security, detection) was re-summoned as five fresh reviewers. Each read `research/IDEAS_BEYOND_THE_BOX.md` against the real code and wrote a full report in `research/council/` (`wireless.md`, `phishing.md`, `redteam.md`, `mobilesec.md`, `detection.md`). This page merges them. It supersedes the ranking in the original list; the original stays for reference.

**What was and was not verified.** Reviewers read code, manifests and Gradle files; the detection reviewer also ran one existing test file (23 passed) and one read-only query on the seed database. No mutation tool, property test or device test was run by anyone, because nothing in the list is built, so there are no mutation scores. The lock-screen notification finding (item 1 below) was re-checked by me directly. Every other "verified" claim is the reviewer's word and has not been independently re-checked. Items nobody could verify are listed at the end.

## 1. Defects in the app today (fix before any new feature)

The council found these in code that already exists. They matter more than any new idea.

| # | Finding | Found by | Fix |
|---|---|---|---|
| 1 | **The lock screen shows where the car is.** The ongoing "Move by" notification and the urgent alarms are `NotificationVisibility.public` (`alarm_scheduler.dart` lines 189 and 307) and the text includes the street name (`session_controller.dart` about line 920). The changelog says lock-screen visibility is private, but that is true only of the prompt channel and the car-stop notification. (Re-checked by me.) | mobile security, red team | Make them private with a street-free public version; show the street only when the person opts in; add a test that every notification sets an explicit visibility. |
| 2 | **Parked position sits in plain storage.** Latitude, longitude and street are in an unencrypted preferences file and in the home-screen widget (`AutomotiveState.kt`). | red team, mobile security | Decide what the widget and car screens may show; encrypt or drop the rest. Without this a vault lock gives false assurance. |
| 3 | **Weather failure reads as "clear".** A failed weather fetch returns a clear result instead of "not checked". The forecast URL comes from the server response with no host check, and the API base URL is accepted without an https check. | wireless | Add a "not checked" state; pin hosts; require https. |
| 4 | **The privacy claim "only k>=5 aggregates leave the phone" is not true today.** The opt-in plate watch sends the plate to `data.cityofnewyork.us`; typed destinations go to `geosearch.planninglabs.nyc`; `reservation_links.dart` puts 6-decimal coordinates into SpotHero and ParkWhiz links. The original list repeated the aggregate-only stance without these exceptions. | red team | Say it accurately in the policy and Masterfile (the stance applies to what the app contributes; these are user-initiated lookups); add "nothing persists" rules to anything destination-related. |
| 5 | **Live server endpoints fail their own privacy test.** `GET /v1/pulse/departures` returns exact counts with no k floor; reports show a "pending" count and confirm at 3; a stable `install_id` is sent with the IP on every report (daily rotation was never built). | red team, wireless | Add a k floor, rotate or retire the id, before designing anything new on top. |
| 6 | **Verdict engine leaks "legal".** (Correction 2026-12-03: the first claim here is withdrawn. Checked against live data, the 10,248 signs without a rule are 8,448 informational, 798 orientation, 527 e-scooter and 6 engine-covered, plus the 469 flagged; nothing was leaking. The other points in this row stand, and the spring-forward hour is fixed.) 10,240 of 59,861 signs (17.1%) were not parsed into rules, yet only 469 signs on 65 blocks are flagged "verify on sign". Unknown sign categories fall back to "unrestricted 7-day". The map list omits meter, side and hydrant inputs that the park-time verdict uses, so the two can disagree. On spring-forward night the 24 h horizon covers only 23 real hours (a one-hour false-legal band). | detection | Widen "Not sure" to unparsed signs; stop the unknown-category fallback; share one evaluation path; add a `stayEnd` parameter (A1 and A2 need it anyway). |
| 7 | **Caution is nearly everywhere.** At noon on 2026-12-03, 7,915 of 12,104 blocks (65.4%) have an "active" construction permit, and all 82,360 permit rows have no purpose text. Zero blocks had the flood flag set, so the flood path could never fire (fixed 2026-12-03: 268 blocks now flagged from the City flood map). | detection | Cap how much of the map can be caution; add a "permit exists, block unclear" info state; fix or remove the flood flag. |
| 8 | **The park record stores less than the screen shows.** The hero turns "allowed plus uncertainty" into "Not sure", but the record keeps only "allowed" and an English headline. `FusedFix.confidence` is computed and nothing reads it. A mock-location flag exists only on navigation fixes, not parking fixes. | detection | Store the uncertainty and a replayable input snapshot; feed fix confidence into the verdict. |
| 9 | **Secure-storage package on a deprecated path.** `flutter_secure_storage` 9.2.4 uses the encrypted-preferences mode that later versions remove. Both the database key and the photo key live there; a plain version bump could trigger the existing "key lost, reset" path and erase the vault. | mobile security | Treat the upgrade as a migration with an on-device test. |
| 10 | **Build provenance gaps.** CI actions are pinned by tag, not commit; the Gradle wrapper has no distribution checksum and there is no dependency-verification file. | mobile security | Pin by hash; add checksums; call the result "build provenance", not "reproducible", until the signing-key decision. |

## 2. Verdicts on every idea

K keep, C change, D defer, X drop. "Council split" marks real disagreement and how I resolved it.

| ID | Verdict | Why, in one line |
|---|---|---|
| A1 Arrive-and-park | **C** | Concentrates "where you will be and for how long". Nothing persists; on-device address index; ordinal bands ("easy / hard"), never minutes; needs `stayEnd`. |
| A2 Park-until | K | Needs the `stayEnd` fix (finding 6). |
| A3 7-day strip | K | Doubles as the "why Not sure" explanation. |
| A4 Wait-then-park | C | Only with fresh suspension data; otherwise "not checked". |
| A5 Errand chain | D | Builds on A1. |
| A6 Cost-aware ranking | K | |
| A7 Move-by notification | **C** (council split) | Detection: keep. Mobile security and red team: it amplifies the lock-screen leak, and Android Live Updates sit expanded on the lock screen and Google advises against them for alerts. Resolution: fix finding 1 first; use an ordinary private ongoing notification; no Live Updates. |
| A8 EV/special curbs | not reviewed in depth | |
| A9 Sign scanner | **C / D** | May only make a verdict more cautious; never open QR codes or links from the camera. Defer. |
| B1 Film/events | **C** | Add-only, caution-only, pinned host, schema check, "not checked" when stale; cap caution prevalence (finding 7). |
| B2 Snow/flood | K | Add-only; first make the flood flag work (finding 7). |
| B3 Hydrant/crosswalk note | C | Say plainly "we cannot measure this". |
| B4, B5 | K | |
| C1 Network ledger | **C** | An audited Dart client cannot see the map's native tile requests to `tiles.openfreemap.org`, the biggest leak; add a declared out-of-band entry. Store hosts and sizes only, never URLs (the plate lookup puts the plate in the URL). |
| C2 Offline basemap | K, scope up | Real blockers: glyphs, sprites and the style file also hit the tile host; the OSM/ODbL decision; PMTiles support in the current map plugin is unverified. Cheap interim: limit the camera to the borough. |
| C3 Vault lock | **C** | Design: an app-level biometric gate on vault screens; keep the database key unbound (the background plate-watch job opens the database without a screen); optionally bind only the photo key; do not invalidate on new fingerprint enrolment. Useless without findings 1 and 2. |
| C4 Verdict receipts | **C** (worst privacy downside of the ten) | A durable, precise, hash-chained location log that is hard to delete. Rebuild: per session, shreddable, rounded positions in packets, opt-in when included, replayable input snapshot, no legal-proof claim. A signature from the phone's own key proves only "this phone wrote it". |
| C5 Supply chain | K | Reword as provenance (finding 10). |
| C6 Rules hardening | **K, rescoped** | "Same verdict a week later" is false without preconditions (holidays, permits, school heuristic, pack age). A "DST boundary hour" property is vacuous at the evaluator, which runs on wall-clock values; the real defect is the 23-hour horizon. The official alternate-side calendar is not an independent oracle; use statutory-versus-official and calendar-file drift checks. Prerequisite: decouple the localisation import so engine tests run without Flutter. |
| C7 Exported-component and backup test | **K, move to first** | Must land before any new entry point. Also pin the backup flags, which no test guards today. |
| C8 Anonymous contributions | **D** | Fix the live endpoints first (finding 5). Attacks to design against: count differencing, timing, linkage, sparse blocks, fake installs, source IP. |
| C9 Transparency log | C / D | Separate key and an external head; blocked on the signing key anyway. |
| C10 Location sanity | **C** | Premise was wrong: the mock flag exists only on navigation fixes. Build the parking-side trust input first. |
| C11 No-bias rule | K | No objections raised. |
| D1 Zero-permission auto-park | **C, shrunk** (council split) | (a) Samsung Routines opening a link: drop; the app already has a Bluetooth receiver, auto-pin service and notification, the deep link does not exist, and the routine's disconnect trigger is unverified. (b) NFC: Samsung's "NFC tagged" trigger needs no app code but can only open the app; our own tag link adds attack surface; defer. (c) Android Auto: keep what exists. Any new park entry: no parameters, not browsable, always a "Save position here?" confirmation, rate-limited and logged. Detection said keep; the other three said change. |
| D2 Tile and shortcuts | **C** | Generic text on a locked phone; no position in labels. Primary route for D1 now. |
| D3 Voice | C | Same locked-phone rule. |
| D4 Share / valet card | **C** | Plain text and coordinate links only, no plate, coarse position by default, preview before sharing, never parse inbound shares; a saved card file must be added to "Delete all my data" (its temp-file list is fixed). |
| D5 Haptics | K | |
| E1 to E4 | K, with notes | DeX shows the vault on an external display: check secure-screen flags there. E4 needs C7. |
| E5, E6 | not contested | |
| F1 Open curb export | C | Check licence; export only what the pack already is. |
| F2 Local knowledge | **D** | The k>=5 rule does not stop poisoning when there are no accounts. If built: structured tags only, no free text or links, notes may only raise caution. |
| F3 Ticket explainer | **C** | Explain a code; never say a notice is genuine; never follow pasted URLs; show a scam-warning card for pasted links; link only to a fixed set of nyc.gov Finance pages; render OCR text as plain text. Ship-blocking check: confirm the official payment domains, which nobody did. |
| F4 311 loop | K | Also clear or mark sensitive the 311 location text left on the clipboard. |
| F5 | not contested | |
| Section 8 | D (items 1, 2, 3, 5), **X** (item 4, car as sensor) | Item 2 has survivorship bias. |

## 3. What the council says is missing (about 60 items; the strongest)

- One central URL opener with a host allow-list and a test that fails on any direct launch call (three call sites open links without a host check and are safe only because callers pass constants).
- An external-entry policy: every non-UI way into the app is listed, confirm-only, rate-limited and logged.
- A plain-text rule for every third-party string, with bidirectional-control stripping.
- A diff preview on settings import; clear sensitive text from the clipboard.
- A scam-awareness card (ticket and payment lookalikes) and publishing the release signing fingerprint against fake-APK updates.
- A network security configuration (no cleartext, system certificates only); Wi-Fi-only guard for large downloads; a Private DNS hint; clear captive-portal errors; a CI test that proves offline mode makes no requests. Pinning TLS to public NYC hosts is not worth it; pin only a self-hosted API.
- Exposure review of the home-screen widget and recent-apps preview; EXIF stripping on any shared photo; a Play declarations check.
- Clock-skew handling; "permit exempt" must not read as a plain "Yes"; a silent catch in the unreadable-signs lookup; ledger must never log query strings.
- Release-gate metrics per idea: false-legal rate, Not-sure rate, stale-data rate, reroute rate, caution prevalence. Claiming a false-legal rate under 1% needs about 300 clean labelled cases.

## 4. The revised order

**Wave 0, fix what exists (before anything new):** private lock-screen notifications and a notification-visibility test (1); C7 exported-component and backup-flag test; weather "not checked" plus host and https checks and the central URL opener (3); verdict honesty: unparsed signs to "Not sure", unknown-category fallback, one evaluation path, `stayEnd`, store uncertainty (6, 8); permit caution cap and the flood flag (7); server k floor and install-id rotation (5); correct the privacy policy and Masterfile wording (4); plan the secure-storage migration (9).
**Wave A (permission-light):** D2 shortcuts and tile (confirm-only), A3 seven-day strip, A2 park-until, C3 app-level vault gate, C1 network ledger with the declared tile entry, C6 rescoped tests.
**Wave B (trust):** C4 redesigned, C10 parking-side trust input, A7 as a private notification.
**Wave C (signature feature):** A1 arrive-and-park with its privacy rules, A6, A4.
**Wave D (data and devices):** B1, B2, E1 to E4, F3, F4.
**Waiting on owner decisions:** C2 (OSM/ODbL), C8 and C9 (backend, signing key), F2, hosting, the F1 licence check.

## 5. Could not be verified

Samsung Routines disconnect trigger and locked-screen behaviour on the Fold 5; PMTiles support in the map plugin version in use; whether Flutter honours a network security configuration; StrongBox and Knox Vault behaviour on the Fold 5; DeX behaviour; Android 16 Live Updates on the owner's firmware; ML Kit network behaviour; backend logging; whether vault files fall outside the backup rules; the official payment domains for F3; Android Auto host validation in release builds. Dataset identifiers for B1 and B2 and the current open curb-data specification (from the original list) are still unchecked.
