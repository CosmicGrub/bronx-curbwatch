# Bronx CurbWatch: Masterfile (canonical)

Version 0.11.0 built 2026-12-01 (pubspec 0.11.0+15; previous 0.10.0+14 at `83b83b5`, 0.9.3+13 shipped at `efb286b`, 0.9.2+12 at `131e303`, 0.9.1+11 at `2a4d65a`, 0.9.0+10 at `78836a3`, 0.8.1+9 at `3429293`, 0.8.0+8 at `7271a92`, 0.7.0+7 at `902a4e2`; 0.6.0+6 tag `v0.6.0` = `db0446a`, local only, CI red: section 21) · 2026-12-01 · Amend in place. Companion files: `CHANGELOG.md`, `curbwatch-architecture.svg` (v0.6.0 labels), `PRIVACY_POLICY.md` (draft for owner review).

Contents: 1-11 original sections (kept as history, with 0.6.0 amendments marked) · 12 How to resume · 13 Build chronicle · 14 Roadmap ledger · 15 Operations runbook · 16 Known limitations register · 17 Decision log · 18 Repository custody · 19 Team structure and process · 20 Architecture (0.6.0 module map) · 21 Post-ship findings (0.6.0) · 22 v0.7.0 roadmap candidates (ranked master list) · 23 Map experience roadmap (23.7: data finding) · 24 Go-live plan (researched 2026-12-01) · 25 Next steps after 0.8.0.

All status words describe the working tree on 2026-12-01. **"Done" never means device-tested: no device or emulator has ever run this app.** Teams S (settings) and L (localisation) were still running when this was written; their rows are marked PENDING.

## 1. Purpose
Offline-first Bronx curb-rule engine: given vehicle, mission and time, answer whether a curb is legal now and for the mission horizon, alert before restrictions start, and help with receipts, paper signs and summons defenses. Includes Android Auto and CarPlay parking surfaces.

## 2. Components
| Layer | Path | Notes |
|---|---|---|
| ETL | `backend/etl/ingest_and_parse.py` | Socrata ingest, MUTCD sign-text parser, SQLite pack schema v3, `--fixture` offline mode |
| API | `backend/api/main.py`, `pack_manifest_sync.py` | Overrides (holidays, ASP calendar, NWS, Yankees lockout; carries `serial` + `valid_until` and an Ed25519 signature when a key is set), packs, delta (always 501), departure pulse, community reports |
| Engine | `mobile/lib/core/engine/rule_evaluator.dart` | Pure and deterministic. All rule logic lives here |
| Storage | `core/storage/*` | Local curb DB; hardware-locked profile (SQLite singleton + HMAC-SHA256, Keystore secret) |
| Location | `core/location/*` | GPS + LinkNYC RSSI/RTT side-of-street fusion, Bluetooth auto-pin, meter drift guard |
| OCR | `core/ocr/*` | On-device ML Kit, adaptive binarization, receipt/sign/summons parsers, 7-point audit, boot/tow shield |
| Session | `core/session/session_controller.dart` | Orchestrator |
| UI | `features/*` | Lock sheet, map, curb inspector, vault, dispute PDF/CSV export |
| Android native | `mobile/android/**` | Car App Library 1.7.0 (PARKING), Bluetooth ACL receiver, Wi-Fi RTT bridge, home-screen widget (`CurbWidgetProvider`) |
| Open Data client | `core/sync/nyc_open_data.dart` | Key-less Socrata client: street closures, plate lookup; `ClosureMatcher` |
| Voice / Diagnostics | `core/voice/*`, `core/diagnostics/*` | Optional TTS readout; local-only crash log |
| iOS native | `mobile/ios/Runner/CarPlay/*` | CPPointOfInterestTemplate, CPInformationTemplate (never compiled) |
| 0.6.0 modules | see section 20 | Discovery, automation, tickets/311, privacy vault, hardening, signing; settings hub (Team S) and i18n (Team L) pending |

## 3. Rule semantics (canonical)
- Precedence: No Stopping(0) > No Standing(1) > No Parking(2) > Commercial Loading Only(3) > Metered(4) > ASP(5) > Unrestricted(6).
- Missions: park unattended (24 h horizon), active loading (2 h), quick drop-off (15 min), spot sniper (8 h). No Stopping binds all; No Standing exempts quick drop-off; No Parking and ASP bind unattended parking and spot sniper; metered excludes quick drop-off.
- Grace 5 min after a restriction starts or meter expires; not for No Stopping or No Standing.
- Curb fit: usable length >= vehicle length + 3 ft. Hydrant mask 15 ft.
- Trucks: overnight residential ban 9 PM to 5 AM (IBZ exempt), 3 h commercial cap, parkway commercial ban.
- Other: 7-day vehicle guard, construction permits, stadium lockout, snow/flood warnings, ACE corridors, sweeper-myth lock, pay-ahead meter math.
- Time convention: NYC wall-clock stored as naive UTC-flagged DateTime (`NycClock`).

## 4. Native contracts
- `com.bronxcurbwatch/automotive`: Dart to native `ping`, `updateNearbyCurbs`, `updateSession`, `drainPendingActions`; native to Dart `onParkHere`, `onRouteToCurb`, `onFlipSide`, `onDeparture`, `onCarConnected`.
- `com.bronxcurbwatch/bluetooth`: `listBondedDevices`, `setTargetDevice`, `getTargetDevice`, `drainEvents`, event `onBluetoothEvent`.
- `com.bronxcurbwatch/rtt`: `scan`, `range`, `capabilities`.

## 5. API
`GET /healthz`, `GET /readyz` (load balancer only; read-only probe, 5 s cache, rate limited 60/min per client), `GET /metrics` (optional bearer token), `GET /v1/status/overrides` (signed with `serial`/`valid_until` when `CURBWATCH_MANIFEST_SIGNING_KEY` is set; the app does not verify it), `GET /v1/packs/manifest` (optionally Ed25519-signed), `GET /v1/packs/download/{boro}`, `GET /v1/curbs/delta` (501, full pack only), `POST|GET /v1/pulse/departures`, `POST|GET /v1/reports` (five kinds: `hydrant_blocked`, `sign_missing`, `sign_damaged`, `curb_blocked`, `rule_wrong`), `GET /v1/reports/flagged` (hint feed, not consumed by the app). Limits: GET 120/min, reports 6/min, pulse 6/min per client, body cap 8192 bytes (413), 429 carries `Retry-After`.

## 6. Verification state (honest; amended 2026-12-01 for 0.6.0)
- Verified by running: backend `pytest` and Flutter tests on a development machine (counts are generated by `tools/audit/counts.sh`, never typed: 70 pytest / 578 Dart at the pre-bump release gate; `tools/verify_all.sh` is the source of truth). GitHub CI has never been green (section 21); the 0.5.0 release APK built, signed and contained widget, icon and DB; live Socrata ingestion and dataset IDs (0.3-0.5); 311 knowledge-article pages and ParkNYC store IDs fetched 2026-12-01.
- Verified by reading or by unit test only: everything new in 0.6.0 (discovery, automation, tickets, privacy vault, hardening, signing logic). Team H re-ran the claims and countersigned A, B, C, E, G (board, 2026-12-01).
- Not verified: any on-device run; widget on a real launcher; TTS; TalkBack; notifications and motion detection on hardware; Gradle build of the 0.6.0 tree (signing abort path, R8 keep rules); Swift/CarPlay compilation and entitlement; `ios-build`, `etl-refresh` and CI emulator smoke test (never run); web-preview map render; photo encryption, export and delete on a device; `DbPrivacySource` against real SQLite; statute citations and fine/clock defaults.
- 0.7.0 (HEAD `d270d6b` + X-ops fixes): verified by running on a development machine: `pytest` (count: `tools/audit/counts.sh`), the Dart tests as reported by Team H on the working tree; the Dart and Python canonical-JSON signers agree on all four vectors of `manifest_vectors.json`. NOT verified: any device; `flutter build`/Gradle of the 0.7.0 tree (the last real build is the 0.6.0+6 pre-flight); the six machine translations by a human; `PackInstaller` on real downloads; Kotlin widget code under Gradle; `etl-refresh`, `ios-build`, `android-apk`, `android-smoke` on GitHub.
- Seed DB is the live Bronx pack (2026-11-30 data). No backend is hosted, so server-fed overrides, crowd reports and signed manifests are inactive; the app falls back to offline data.

## 7. Open items / backlog (original 0.5.0 list; current status is in section 14)
1. Compile and run Android and iOS native; fix first-build errors.
2. Real ETL run against NYC Open Data; verify dataset IDs and sign grammar coverage.
3. Verify legal citations, fine amounts and DOF clocks; make configurable via server.
4. Widget/integration tests for screens; golden tests.
5. Other boroughs (pack filenames reserved: M, Q, K, R).
6. Apple CarPlay parking entitlement request.

## 8. Sync locations
Repo `docs/`, Google Drive folder "Bronx CurbWatch (Canonical)", memory area `bronx-curbwatch`. All three must match.

## 9. Audit findings (2026-11-30, evidence from the code; the table is history, current status of A1-A14 is in section 14)
| # | Finding | Evidence | Fix (buildable) |
|---|---|---|---|
| A1 | No widget or integration tests | 0 files use `testWidgets`; 4 unit-test files | Widget tests for inspector, vault, settings; `integration_test` smoke on the CI emulator |
| A2 | Session controller is a god object | `session_controller.dart` 627+ lines: alarms, overrides, closures, reports, voice, sessions | Split into services (Overrides, Closures, Alarms coordinator, Reports); keep behaviour identical |
| A3 | Silent failures | 13 `catch (_)` blocks | Route to `CrashLog` with context; show "data may be stale" states |
| A4 | Thin accessibility | 8 Semantics/tooltip uses across the UI | Semantics labels, 48 dp targets, TalkBack pass, high-contrast and large-text tests |
| A5 | Duplicated bootstrap | `main_web.dart` 269 lines vs `main.dart` 84 | One shared bootstrap with platform adapters |
| A6 | No hosted backend; API URL was emulator-only (fixed 0.5.0) | `10.0.2.2` default | Deploy the existing Dockerfile (Fly/Render/Cloud Run), in-app server setting, health indicator |
| A7 | Vault evidence stored unencrypted; photos were in cache (fixed 0.5.0) | `imagePath` from picker | Encrypt vault at rest (Keystore key), "export all" and "delete all my data" in Settings |
| A8 | Bronx-only | borough `'B'` hard-coded in the pack picker; pack names M/Q/K/R reserved | Borough pack manager and per-borough ETL; one shared street normaliser (Python and Dart now duplicate it) |
| A9 | Backend hardening | CORS `*`, no per-IP limits; pulse and reports unauthenticated | Per-IP rate limiting, request size caps, scheduled ETL refresh with signed pack manifest |
| A10 | Unverified targets | Swift/CarPlay never compiled; CI emulator test never run; plugins `flutter_tts`, `package_info_plus`, `share_plus` flagged for old Kotlin plugin | macOS CI job (`flutter build ios --no-codesign`), push to GitHub to run the smoke test, upgrade plugins |
| A11 | Static data | Seed pack is a snapshot; closures cached 6 h only | In-app pack update check with delta sync and a visible data-age badge |
| A12 | Engine gaps | "Why" line/hero card not built; ~131 real signs unclassified | Verdict hero card, "some signs here not understood" warning from per-block unparsed counts |
| A13 | Size and startup | 33.9 MB DB inside a 53.6 MB APK, copied on first launch | Ship the DB compressed, copy with progress, ship an AAB for Play |
| A14 | Release engineering | Local keystore only | Keystore backup procedure, versionCode scheme, Play Console readiness |

## 10. Competitive research (2026-11-30): best feature per app and what we take
Sources: store listings, official NYC pages and vendor posts (listed in the chat reply).
| App | Best feature | Where we stand | Take |
|---|---|---|---|
| SpotAngels | Crowd-verified rules, auto-save parking via car Bluetooth or phone motion, "where drivers usually find spots" | Have Bluetooth auto-pin and a deterministic rule engine; no motion fallback; no "likely spot" signal | R3 motion-based auto-detect; R2 spot-likelihood score; R17 rule-wrong reports |
| ParkNYC / ParkMobile / PayByPhone | Pay, extend, expiry alerts, multi-vehicle, session widget | We read receipts and alert; we do not pay | R7 hand-off to the payment app with the right zone; keep our widget |
| Parkr, ParkSafe, NYC 311 app | Real-time ASP status and rule-change alerts | Official calendar offline; emergency suspensions need a key | Keep calendar; push alerts on rule-change once a backend exists |
| ParkSignal NYC | Alerts when a spot opens | Needs cameras/sensors we do not have | Skip live feeds; use R2 predictions instead |
| ParkUsher | Instant sign scanning | Have OCR sign scan in the vault | Surface sign scan on the inspector (one tap from the verdict) |
| Google Maps | Parking difficulty (Limited/Medium/Easy from historical data), automatic parked-car pin that clears when you drive | No difficulty rating; auto-pin exists | R2 difficulty badge; R3 auto-clear on drive |
| Apple Maps | Auto parked-car pin on CarPlay/Bluetooth disconnect; SpotHero garages | CarPlay source uncompiled | A10 compile CarPlay; R6 garage deep links |
| Waze | Lot suggestions on arrival with arrival time, walk time, cost, EV and accessibility tags; not supported on Android Auto or CarPlay | Our car-screen PARKING app is a differentiator | R5 destination search with walk time; keep car-screen parking |
| Parkopedia | Predicted availability per street segment beats raw real-time | No predictions | R2 transparent heuristic first, learn from departure pulse later |
| ParkMobile Parking Availability | Coloured streets showing chance of a spot (paid tier) | None | R2 map layer |
| Fixed, WinIt, Ticket Wiper, ParkEagles | Odds of winning by violation code, suggested defences, auto-handling, watch for new tickets | Have 7-point defect audit, vault, dispute stages, hearing reminders, plate lookup | R9 dismissal odds from city data (verify query first); R10 background plate watch |
| NYC Pay or Dispute (official) | Pay, dispute, evidence upload, history | We prepare evidence PDF/CSV; payment stays with the city | Deep link to the official app/site from a ticket |
| NYC 311 app | Report illegal parking with photo and track status; reviewers complain photos are not shown back and closures lack explanation | We have counts-only crowd reports | R8 311 hand-off and status tracking by request number |
| Citizen | Real-time incident alerts, live video, paid safety agents | Off-purpose and privacy-heavy | Skip video and crime features; consider city emergency alerts only |

### Buildable backlog from the research (R-items; written 2026-11-30, current status of every item is in section 14)
- R1 Ticket-risk per street: DONE 0.5.0.
- R2 Spot-likelihood score and map layer: usable curb feet, whether the block is open at the arrival time, ticket pressure, permits and closures; labelled as an estimate.
- R3 Motion-based auto-detect (Activity Recognition) plus Android Auto disconnect, with a "Park here?" prompt and auto-clear on drive.
- R4 Proactive "Park here?" notification showing the verdict.
- R5 Destination search (NYC GeoSearch, no key) ranking nearby blocks at arrival time with walk distance.
- R6 Garage fallback with deep links to reservation apps.
- R7 Meter payment hand-off with zone and plate, then receipt scan (verify the apps' link schemes first).
- R8 311 hand-off for blocked hydrant, driveway or illegal parking; status lookup by request number from `erm2-nwe9`.
- R9 Dismissal odds by violation code from `nc67-uf89` hearing outcomes; the full-table query timed out, so test a narrower query before promising it.
- R10 Opt-in background plate watch for new open tickets (WorkManager).
- R17 "Rule is wrong here" report kind that flags a block for ETL review at 3 reports.
- Explicitly rejected: live camera feeds, crime/video feed, paid dispute brokerage.

## 11. Roadmap (status as of the 0.6.0 working tree, 2026-12-01)
1. **Real data**: DONE (live ingest, 82.8% parse, ticket statistics, closures). Remaining: ~131 unclassified signs; per-block unparsed warning (part of A12, not built).
2. **Countdown, widget, voice, lead times, driving mode**: DONE.
3. **Verdict hero card and "Why" line** (A12): DONE (Team D), unit-tested.
4. **Hosted backend, hardening, scheduled ETL** (A6, A9, A11): hardening DONE; deploy configs written, nothing deployed; data-age badge pending.
5. **Quality**: A2, A3, A4, A5 DONE (Team D); A1 IN PROGRESS (no integration test).
6. **Privacy**: A7 DONE for photos (AES-GCM) plus export/delete; vault text and exports are not encrypted (L29).
7. **Prediction and discovery**: R2, R5, R6 DONE (Team A).
8. **Automation**: R3, R4, R10 DONE (Team B).
9. **Ticket ecosystem**: R7, R8, R17 DONE (Team C); R9 NOT BUILT (data finding).
10. **Platforms**: compile CarPlay, run emulator smoke test, borough expansion (A8, A10): not started or never run.
11. **Localisation**: six machine-translated languages (es, zh, zh-Hant, fr, ru, ko; 308 keys) in the 0.7.0 working tree, English default and authoritative; about 880 of 1,158 inventoried strings still English; no native review; RTL languages not shipped.
12. **Settings hub**: Team S running (PENDING).

## 12. How to resume this project (read first in a new session)
1. Repo `/home/claude/bronx-curbwatch` (branch `main`). `main` = `origin/main` at `5601ced` (About-version fix) on top of `db0446a` (tag `v0.6.0`, local only) on top of `9f7f08c` (v0.5.0). Teams L, K, R and F/H work after the tag is uncommitted (about 85 changed or new files): run `git status`, read `docs/CHANGELOG.md` 0.6.0 "Post-ship findings", Masterfile sections 21-22, and read the team board `/home/claude/teamboard/BOARD.md` (outside the repo; not committed).
2. Exactly three canonical docs, amended in place: `docs/MASTERFILE.md`, `docs/CHANGELOG.md`, `docs/curbwatch-architecture.svg`. PDFs of the first two are regenerated into `/home/claude/out/`. Mirror them to Drive folder "Bronx CurbWatch (Canonical)" (id `1oxSPyDdNH9w2ueXwkSAq6ilyCSUrxe3j`) and memory area `bronx-curbwatch` only when the owner/lead says so.
3. Sanity check, in order: `cd backend && pip install -r requirements-dev.txt && python -m pytest -q` (count: `tools/audit/counts.sh --pytest`) then `cd mobile && flutter pub get && flutter analyze && flutter test`. Or run `tools/verify_all.sh` (full gate set, about 25-60 s; `--quick` runs the static gates only). Flutter lives at `/opt/sdk/flutter/bin` in this sandbox.
4. Build outputs go to `/home/claude/out/`. Signing config is `mobile/android/key.properties` or `CURBWATCH_KEYSTORE_*` environment variables; the release build now fails without one (section 15, `tools/signing/README.md`).
5. Next work, by value: (a) get GitHub CI green on one SHA (section 21: commit or remove `language_picker.dart`, decide the tag), then commit the post-tag work by area with `tools/release_git.sh --apply --only <area>` (section 18), (b) on-device pass of 0.6.0 and a real Gradle release build (nothing has ever run on a device), (c) generate the owner's own signing key and CI secrets (section 15), (d) deploy the backend, generate a manifest key, set the repo variables `CURBWATCH_API` and `CURBWATCH_MANIFEST_PUBKEY` (A6), (e) fold in Team S and L results, (f) remaining BACKLOG and IN PROGRESS rows in section 14.
6. Rules that never change: English is the authoritative language (translations live only in `mobile/lib/l10n/*.arb` and Android `values-*/strings.xml`, are labelled machine-translated, and never change a rule or a ticket); honest caveats stay explicit; no live camera, crime or dispute-brokerage features; never push to a repo that is not the owner's; never force-push.

## 13. Build chronicle (dated, every stage)
| Version | Date | Commit | What shipped |
|---|---|---|---|
| 0.1.0 | 2026-11-30 | `49363c9` | Initial full build: ETL + pack schema v3, FastAPI, pure rule engine, HMAC-locked profile, GPS/LinkNYC fusion, OCR and 7-point audit, session orchestrator, UI, Android Auto and CarPlay sources (uncompiled), 56 Dart + 15 backend tests |
| 0.1.1 | 2026-11-30 | `3cc089d` | Web preview entry point, CI build workflow |
| 0.2.0 | 2026-11-30 | `78cf10b` | First verified Android build (Gradle 9.5 / AGP 9.3.1 / Kotlin 2.4.20), signed R8 release APK, split ABIs |
| 0.2.1 | 2026-11-30 | `364bca5` | Startup crash fix (notification icon stripped by R8), English-only lock |
| (docs) | 2026-11-30 | `6384413` | Roadmap added to Masterfile |
| 0.3.0 | 2026-11-30 | `71f38e0` | Live Bronx pack (12,104 segments, 45,877 rules), countdown, settings, ticket reminders, CI emulator smoke test |
| 0.4.0 | 2026-12-01 | `3b5b0c8` | Sign parser rewrite (82.8%), ASP calendar bundled, widget, alert lead times, voice, crash log, dispute tracking, crowd reports API |
| 0.5.0 | 2026-12-01 | `9f7f08c` | Ticket-risk statistics, street closures, plate lookup, vault photo fix, API URL fix, audit and competitive research |
| 0.6.0 | 2026-12-01 | `db0446a` (tag `v0.6.0`, local only; About fix `5601ced`) | Team E backend hardening/deploy; Team A discovery R2/R5/R6; Team B automation R3/R4/R10; Team C tickets R7/R8/R17 (R9 not built); Team D quality and privacy vault; Team G client hardening and manifest verification; fail-closed signing; Team H gates. Team S settings hub shipped; Team L localisation deferred to 0.7.0 (English only bundled). CI red on all runs: see section 21 and CHANGELOG 0.6.0 "Post-ship findings" |
| 0.7.0 (shipped) | 2026-12-01 | `902a4e2` (pushed to `main`; tag `v0.7.0` not pushed: the proxy rejects tag pushes) | Languages es/zh/zh-Hant/fr/ru/ko (machine translation), sign classifier and reserved-space rules (code only), widget deadline fixes (uncompiled), PackInstaller, unified 429, CrashLog queue, quiet-hours-for-prompts opt-in, ETL guards, signed overrides (server side), delta 501, read-only readyz, CI gates and tag trigger, iOS Podfile, release tooling, map scaffold (unwired). See CHANGELOG "Unreleased 0.7.0" |
| 0.8.0 | 2026-12-01 | `7271a92` (shipped) | Kerb lines (beta) and car halo behind a setting, map-view button (Flat/Tilt/Drive), app-side signature/expiry/rollback check of overrides and manifest (active only with a pinned key), `axis_deg` in the ETL, ops smoke check, privacy-policy draft, go-live plan. Not device-tested |
| 0.8.1 | 2026-12-01 | `3429293` (shipped) | Departure ping and block-report lookups are opt-in (`shareDepartures`, default OFF); privacy policy and L49 updated. Not device-tested |
| 0.11.0 | 2026-12-01 | (this build) | Transit pack (stations, entrances, lines, bus stops, bus lanes, camera routes) drawn on the Transit button, "Transit here" notes, zone tap sheet and key, transit radius setting. Info only; camera status derived and unconfirmed. Not device-tested |
| 0.10.0 | 2026-12-01 | `83b83b5` | Guide me to the car (compass arrow, optional vibration and voice, screen-reader announcements, honest accuracy wording), Car not there? (Bronx tow pound from nyc.gov), garage level read from the spot photo, leave-by line. Not device-tested |
| 0.9.3 | 2026-12-01 | `efb286b` | Walk back to the car (distance, direction, maps-app directions with Walk/Transit/Bike/Drive), parking record in the vault, auto side-of-street from driving heading, photo prompt after auto-park. Not device-tested |
| 0.9.2 | 2026-12-01 | `131e303` | Photo of my spot: spotPhoto vault kind, parked-card chip/thumbnail, Add photo after parking, vault tab My spots. Not device-tested |
| 0.9.1 | 2026-12-01 | `2a4d65a` | First-run button tour (`map_guide.dart`, 16 controls, re-openable in Settings), map blink fix (`DrawSignature`, add-then-remove redraw), feedback messages on Zones/Transit/Day-night. Not device-tested |
| 0.9.0 | 2026-12-01 | `78836a3` | Photo geotags: camera-taken vault photos record where they were taken (on the phone only), `geotagPhotos` setting (default on), paper signs filed under the geotag's block. Not device-tested |

Note: `/home/claude/out/` also holds `BronxCurbWatch-1.0.0-*.apk` files that match no tag or commit in this repo; treat them as unrelated until the owner confirms.

## 14. Roadmap ledger
Status: DONE, IN PROGRESS, BACKLOG, NOT BUILT (data finding), REJECTED. Verification: unit-tested, compiled, device-tested, unverified. **No row is device-tested**: no device or emulator has ever run this app. Reflects the working tree on 2026-12-01 after Teams A-H reported; Teams S and L are PENDING and not in the counts.

| ID | Item | Status | Version | Verification |
|---|---|---|---|---|
| R1 | Ticket risk per street | DONE | 0.5.0 | ETL live-run, Dart unit test (`street_risk_test.dart`), tables verified in APK; device-unverified |
| R2 | Spot-likelihood score and map layer | DONE (Team A) | 0.6.0 | unit-tested; H-signed; heuristic weights are judgement calls, not fitted |
| R3 | Motion auto-detect + "Park here?" (opt-in) | DONE (Team B) | 0.6.0 | unit-tested (`parking_detector_test.dart`); H-signed; not Gradle-built, not device-tested |
| R4 | Proactive "Park here?" notification | DONE (Team B) | 0.6.0 | unit-tested; never starts a session without a tap; private lock-screen visibility; not device-tested (L33); `handleResponse` park path had no end-to-end test at H's last coverage check |
| R5 | Destination search (NYC GeoSearch) | DONE (Team A) | 0.6.0 | unit-tested; 429 cooldown; walk estimate = straight line x1.3 at 80 m/min |
| R6 | Garage fallback with deep links | DONE (Team A) | 0.6.0 | unit-tested; only spothero.com and www.parkwhiz.com over https; ParkWhiz URL HTTP 200; SpotHero prefill params NOT verified (L15); no prices |
| R7 | Meter payment hand-off | DONE (Team C), hand-off only | 0.6.0 | unit-tested (`ticket_ecosystem_test.dart`); official ParkNYC store IDs verified 2026-12-01; zone number copied only when 4-8 digits; no payment, no ParkMobile (D13); link-open untested on a device |
| R8 | 311 hand-off and status | DONE (Team C) | 0.6.0 | unit-tested; opens the official NYC311 article page (it does NOT open or prefill the report form); status lookup by request number from `erm2-nwe9` (`lookup311`) plus a local tracker; not device-tested |
| R9 | Dismissal odds by violation code | NOT BUILT (data finding) | - | `nc67-uf89` is not representative: 77% of rows lack hearing status; 2016-18 not-guilty share 45.9% vs DOF FY26 citywide 24.18%. Odds would mislead (D12); `ticket_odds.py` removed |
| R10 | Opt-in background plate watch (12-hourly, WorkManager) | DONE (Team B) | 0.6.0 | unit-tested; plate text scrubbed from logs; Doze-limited, timing not guaranteed; R8 keep rules unverified by a build (L24); not device-tested |
| R11-R16 | number unused | - | - | no definition exists in the repo, Masterfile, changelog, board or memory (searched 2026-12-01); not invented. The lead may assign them |
| R17 | "Rule is wrong here" report kind | DONE (Team C, E) | 0.6.0 | kind in backend, app labels and inspector (H-checked identical); `GET /v1/reports/flagged` feed at 3 reporters; no ETL or app consumer reads the feed yet (L36) |
| X1-X3 | Live camera feeds; crime/video feed; paid dispute brokerage | REJECTED | - | out of scope, privacy/legal (D9) |

| ID | Audit item | Status | Version | Verification |
|---|---|---|---|---|
| A1 | Widget/integration tests | IN PROGRESS | 0.6.0 | widget tests for discovery, hero, accessibility, privacy, bootstrap; no `integration_test` smoke yet; `session_controller` and `automation_service` lightly covered |
| A2 | Split session controller | DONE (Team D) | 0.6.0 | unit-tested (`session_services_test.dart`); public API unchanged; behaviour-preserving by H's reading |
| A3 | Silent failures to CrashLog | DONE (Team D) | 0.6.0 | `no_silent_catch_test.dart` enforces it (it flagged 3 catches in Team S's files earlier on 2026-12-01; it passed in X-F's last run) |
| A4 | Accessibility | DONE (Team D) | 0.6.0 | `accessibility_test.dart`, 48 dp, Semantics, 1.6x text; TalkBack never run |
| A5 | Shared web/mobile bootstrap | DONE (Team D) | 0.6.0 | `app_bootstrap_test.dart` |
| A6 | Hosted backend | IN PROGRESS | 0.6.0 | Dockerfile, `fly.toml`, `render.yaml` written; never deployed (no Fly/Render account) |
| A7 | Vault encryption, export/delete | DONE (Team D), photos only | 0.6.0 | AES-256-GCM photos, export zip, delete-all unit-tested with fakes; vault text and exports unencrypted (L29); key lost if Keystore cleared (L28); not device-tested |
| A8 | Other boroughs | BACKLOG | - | pack names M/Q/K/R reserved |
| A9 | Backend hardening | DONE (E backend, G client) | 0.6.0 | 70 pytest; app verifies signatures only when a key is pinned (L5, L31) |
| A10 | Compile Swift/CarPlay, run CI smoke | IN PROGRESS | 0.6.0 | `ios-build` job written (red twice at pod install, fix pending, L30); smoke test never run; Swift never compiled |
| A11 | Pack update and data-age badge | IN PROGRESS | 0.6.0 | `etl-refresh` workflow written, never run; in-app data-age badge not built |
| A12 | Verdict hero card, unparsed warning | DONE (Team D), hero only | 0.6.0 | `verdict_hero_test.dart`; the "some signs here not understood" per-block warning is NOT built (L9) |
| A13 | Compressed DB, AAB | BACKLOG | - | - |
| A14 | Release engineering | IN PROGRESS | 0.6.0 | fail-closed signing, pinned certificate check, CI secrets written; not Gradle-built end to end; owner must create their own key (L32) |

Counts (25 defined items: R1-R10, R17, A1-A14; plus 3 rejected and 6 unused numbers): **DONE 17** (R1-R8, R10, R17, A2, A3, A4, A5, A7, A9, A12), **IN PROGRESS 5** (A1, A6, A10, A11, A14), **BACKLOG 2** (A8, A13), **NOT BUILT 1** (R9), REJECTED 3 (X1-X3), number unused 6 (R11-R16). The Team S settings hub and Team L localisation have no ledger IDs yet and are PENDING. "DONE" never means device-tested.

## 15. Operations runbook
**Test.** Backend: `cd backend && pip install -r requirements-dev.txt && python -m pytest -q tests`. App: `cd mobile && flutter pub get && flutter analyze && flutter test`.
**Build ETL pack (live).** `cd backend && python etl/ingest_and_parse.py --borough B --out out --manifest` then `python etl/add_ticket_risk.py` (about 2 min) and `python etl/verify_pack.py`; offline: add `--fixture`. Optional `SOCRATA_APP_TOKEN`. Install into the app: `cp out/bronx_curbs_seed.db ../mobile/assets/db/bronx_curbs_seed.db` and bump `bundledSeedRevision` so installs upgrade. Scheduled: `.github/workflows/etl-refresh.yml` (Mondays 06:17 UTC, never run yet).
**Build app.** `cd mobile && flutter build apk --release --split-per-abi --dart-define=CURBWATCH_API=https://<host>`. Gradle wrapper jar and scripts are git-ignored; `flutter build apk` copies them from the Flutter SDK when missing, and `gradle-wrapper.properties` is tracked (from reading the Flutter tool; unverified on a fresh clone).
**Sign.** Release builds fail closed. Provide either `mobile/android/key.properties` (keys `storeFile`, `storePassword`, `keyAlias`, `keyPassword`, pointing at a `.jks` outside the repo) or the environment variables `CURBWATCH_KEYSTORE_FILE`, `CURBWATCH_KEYSTORE_PASSWORD`, `CURBWATCH_KEY_ALIAS`, `CURBWATCH_KEY_PASSWORD`. With neither, `assembleRelease` aborts; `-PallowDebugSigning=true` or `ALLOW_DEBUG_SIGNING=1` produces a `-debugsigned` throwaway build. Check any APK with `tools/signing/verify_apk.sh <apk>` against the pinned `tools/signing/release-cert.sha256`. CI needs the secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`. **Key custody:** the current keystore was generated in an automated sandbox and is stored next to its password; generate your own long-term key on a machine you control, use Play App Signing with a separate upload key, back up the keystore and passwords in two places outside the repo, then update the pinned fingerprint. Losing the key blocks updates of installed apps. Details: `tools/signing/README.md`.
**Manifest signature.** `cd backend && python -m api.manifest_signing keygen`; put the private key in the server secret `CURBWATCH_MANIFEST_SIGNING_KEY` and the public key (base64) in the repo variable `CURBWATCH_MANIFEST_PUBKEY`. Until that variable is set at build time the app verifies nothing.
**Release.** Bump `mobile/pubspec.yaml` version and versionCode, update CHANGELOG and Masterfile, run `tools/verify_all.sh`, build, verify with `tools/signing/verify_apk.sh`, regenerate PDFs, then `tools/release_git.sh` (dry run by default, never pushes) and tag `vX.Y.Z` after the owner pushes.
**Deploy backend (from `backend/README.md`, written by Team E; nothing here has been run).** Fly: `fly auth login`; `fly launch --copy-config --no-deploy --name <unique>` (edit `NWS_USER_AGENT` contact first); `fly volumes create curbwatch_data --region iad --size 1`; `fly secrets set CURBWATCH_METRICS_TOKEN=$(openssl rand -hex 24)`; optional `CURBWATCH_MANIFEST_SIGNING_KEY` from `python -m api.manifest_signing keygen`; `fly deploy`; `fly ssh sftp shell` then `put bronx_curbs_seed.db /data/packs/bronx_curbs_seed.db`; check `curl https://<app>.fly.dev/readyz`. Render: Blueprint from `backend/render.yaml` (paid plan for the disk). Local: `docker compose up --build api`. Keep exactly one Fly machine (SQLite on one volume; rate limits are per process).
**Backend environment variables.** Full table in `backend/README.md` (rate limits, body cap 8192, CORS, trust-proxy, metrics token, required packs, signing key).
**PDFs.** run `tools/audit/build_docs_pdf.sh /home/claude/out` (pandoc + wkhtmltopdf for MASTERFILE and CHANGELOG; it appends a visible stamp line `src:<sha256 prefix of the .md>` (this wkhtmltopdf cannot write a Title or footer)). The gate compares that stamp with the current `.md` and requires the pubspec version in the PDF text (content check, not mtime), so regenerate after every doc edit. **Counts.** `tools/audit/counts.sh` prints `pytest=` and `dart_tests=`; docs must quote these, never type them (README carries `<!--count:...-->` markers that the gate compares).

## 16. Known limitations register
Status: OPEN, PARTLY CLOSED, CLOSED (evidence kept). Reworked 2026-12-01 by X-F against the code and the board. Closed means fixed in code and unit-tested, never device-verified.

| # | Limitation | Impact | Status | Source |
|---|---|---|---|---|
| L1 | No on-device run of any build | Any UI/native/permission bug is undiscovered | OPEN | Verification state |
| L2 | Swift/CarPlay never compiled; needs Apple entitlement | iOS parking surface unusable | OPEN | A10 |
| L3 | CI runs exist since 2026-12-01 but none has been green: `android-apk` fails before the APK build (Java 17 on 0.5.0; the About-version test and then a missing `language_picker.dart` on 0.6.0), so the emulator smoke test (`android-smoke`) has never executed; `etl-refresh` never run | Workflows may need further fixes; no signed CI artifact exists | OPEN | A10, A11, section 21 |
| L4 | Backend never deployed | Overrides, reports, pulse, pack updates inactive in the app | OPEN | A6 |
| L5 | App-side manifest signature verification | Implemented in Dart (`manifest_signature.dart`, Ed25519, cross-language fixture, verified before any pack field is read). Effective only when a public key is pinned at build time (L31) | CLOSED in code; see L31 | Team G |
| L6 | Crowd-report threshold can be faked with many IPs or install ids (reporter id is client chosen; daily cap is per token) | Reports can be gamed; the `rule_wrong` feed is a hint only and never changes a verdict | OPEN | backend/README, E review |
| L7 | Rate limits are per process and in memory | Valid only with one worker/machine | OPEN | backend/README |
| L8 | `/v1/packs/manifest` re-hashing the 34 MB pack per request | Hash is now cached on (path, mtime, size, inode) and re-computed when the pack changes (`test_manifest_cache.py`) | CLOSED | Team G |
| L9 | Signs the parser cannot turn into a rule. Measured by Team K on a fresh Bronx dump (`nfid-uabd`, 59,861 usable signs; `tools/gaps/GAPS.md` K1; the older "~131 signs / 17.2%" figure was not reproducible): 7,965 unparsed texts before K's work, mostly bus panels and info signs; after it 49,621 rules, 8,429 informational, 527 other-vehicle, 809 orientation panels and 469 `verify_on_sign` (387 of them "DESCRIPTION NOT AVAILABLE", about 82 real unreadable signs; about 50 seasonal farmers-market signs cannot be stored, K2). 331 of 13,402 blocks (2.5%) carry at least one verify-on-sign sign. K's +40 rules exist only in code: the shipped seed pack is not rebuilt (owner decision, K3). The per-block "some signs here not understood" warning is not built (A12, K5) | Verdict can miss a rule on those blocks without telling the user | OPEN | 0.4.0, A12, GAPS.md K1 |
| L10 | LinkNYC dataset lacks BSSIDs | Side-of-street falls back to GPS + 1-tap flip | OPEN | 0.3.0 |
| L11 | Statute citations, fines, DOF clocks unverified | Do not treat as legal advice | OPEN | Section 6 |
| L12 | Bronx only | Other boroughs unsupported | OPEN | A8 |
| L13 | Vault photos are now encrypted at rest (AES-256-GCM, Keystore/Keychain key); vault text fields, the SQLite DB and exported PDF/CSV/zip files are not (see L29) | Partial privacy gain; risk remains on a compromised device | PARTLY CLOSED | A7 |
| L14 | Spot-likelihood weights are judgement calls; walk time is straight-line x1.3 at 80 m/min | Estimates, not predictions | OPEN | Team A |
| L15 | SpotHero search params not verified to prefill; no garage prices (ParkWhiz URL returned HTTP 200) | Deep link may open a blank search | OPEN | Team A |
| L16 | Map redraw was unserialised (duplicate likelihood circles) | Redraws now run through `CoalescingRunner` (never overlap, latest trigger wins; `coalescing_runner_test.dart`) | CLOSED | Team G |
| L17 | Discovery panel overlapped the top HUD on small screens | Shared overlay layout (`map_overlay_layout.dart`, `map_overlay_layout_test.dart`) | CLOSED (not seen on a device) | Team G |
| L18 | Destination ranking did about 30 vault reads per search | One vault snapshot per pass (`ranking_vault_reads_test.dart`: 30 curbs, 1 read) | CLOSED | Team G |
| L19 | Gradle wrapper jar/scripts are git-ignored | `flutter build apk` copies them from the Flutter SDK and `gradle-wrapper.properties` (pins Gradle 9.5.0) is tracked; this is from reading the Flutter tool and CI comments, not from a fresh-clone build | OPEN (unverified) | custody audit |
| L20 | No LICENSE file | Legal reuse terms undefined; owner decision | OPEN | custody audit |
| L21 | "Park here?" prompt needs a live Flutter engine; a killed app replays the queue on next run | Late or missed prompts | OPEN | Team B |
| L22 | Android Auto disconnect is observed in MainActivity, so the app must be alive | Disconnect trigger can be missed | OPEN | Team B |
| L23 | Parking detector `onSpeed` input was unfed | `SpeedFeed` now feeds it from a 10 s medium-accuracy position stream only while a decision is pending (`speed_feed_test.dart`); needs location permission already granted | CLOSED in code (battery and accuracy untested on a device) | Team G |
| L24 | R8 keep rules for the plate-watch worker, motion receivers and WorkManager foreground service are written (`proguard-rules.pro`, from reading the merged-manifest rules and the 0.5.0 seeds.txt) but no release build of the 0.6.0 tree has proven them | Release build might drop or break plate watch or motion detection | OPEN | Team B, G |
| L25 | Plate watch runs 12-hourly under Doze limits; timing not guaranteed. Flutter floor raised to >=3.38.0 (workmanager ^0.10.10), play-services-location 21.3.0 | Late alerts; toolchain pin | OPEN | Team B |
| L26 | The 0.6.0 tree has not been built with Gradle by any team (the 0.5.0 build was) | Native build errors possible | OPEN | Team B, H |
| L27 | Team C: R7/R8 open external pages only, so the user finishes in another app; 311 status lookup depends on `erm2-nwe9` availability; R9 absent by design (D12) | Hand-offs not tested on a device | OPEN | Team C |
| L28 | Vault photo key lives in the Android Keystore / iOS Keychain; if it is cleared (uninstall, "clear data", `Delete all my data`) encrypted photos become permanently unreadable | Evidence photos can be lost; no key backup exists by design | OPEN | Team D |
| L29 | Vault text (plates, amounts, notes), the SQLite DB and exported PDF/CSV/zip files are unencrypted; exports are deleted after sharing and swept at launch, but a share target keeps its own copy | Disclosure risk on a compromised device or through the share target | OPEN | Team D |
| L30 | `ios-build` CI job ran twice (`46571802994`, `46573556108`) and failed both times at `pod install` (`google_mlkit_commons` needs iOS 15.5; no Podfile platform). Podfile (`platform :ios, '15.5'`) and deployment target 15.5 are now in the working tree, never run on a Mac; the job is `continue-on-error` until green once. CarPlay Swift has still never been compiled | The Dart code and iOS project may not compile; CarPlay Swift is part of it | OPEN | Team D, F/H |
| L31 | Manifest signature verification works only when `--dart-define=CURBWATCH_MANIFEST_PUBKEY` (or `_PUBKEYS`) is set at build time; the CI variable `CURBWATCH_MANIFEST_PUBKEY` is passed but unset, and no server signing key exists. With no key pinned the app verifies nothing. The signed overrides document (`serial`, `valid_until`) is not verified by the app at all (L38) | Signed manifests protect nothing until the owner generates and pins a key | OPEN | Team G, H |
| L32 | The pinned release certificate belongs to a keystore generated in an automated sandbox and stored beside its password | Lockout or leak risk; existing debug-signed installs will not update in place. Owner should generate their own key, use Play App Signing, update `release-cert.sha256` | OPEN (owner action) | Signing, H review |
| L33 | Prompt notifications, motion detection, lock-screen privacy, widget, TTS and TalkBack behaviour have never been tested on a device | Real-world behaviour unknown | OPEN | Team B, D |
| L34 | Repository `CosmicGrub/bronx-curbwatch` exists and `main` is pushed (through `5601ced`), but the push of tag `v0.6.0` was rejected by the proxy (tag is local only); branch/tag protections, secrets and variables are not set; post-tag work is uncommitted | Single point of loss for the tag and the post-tag work; CI has no signing secrets so push builds fail closed by design | PARTLY CLOSED (owner action for protections, secrets, tag) | Section 18 |
| L35 | Test coverage gaps at H's last coverage check: `automation_service` 32%, `prompt_notifier` 51%, `plate_watch` 52%, `session_controller` light; no test drives the park-action response end to end | Regressions in automation paths may pass the suite | OPEN | Team H |
| L36 | `GET /v1/reports/flagged` has no consumer: the app does not read it and no ETL step applies it | `rule_wrong` reports do not yet lead to any rule review automatically | OPEN | Team C, E |
| L37 | Teams S (settings hub) and L (localisation) | Superseded by L40-L41; S shipped in 0.6.0, L is in the 0.7.0 tree | CLOSED (see L40, L41) | Teams S, L |
| L38 | The overrides signature, `valid_until` and `serial` were produced by the server but the app never checked them | **CLOSED IN CODE in 0.8.0** (`freshness_guard.dart`, 13 tests) but INERT in every build until a signing key exists and its public half is pinned with `--dart-define=CURBWATCH_MANIFEST_PUBKEY` (see L31); until then overrides are trusted as the transport delivers them | PARTLY CLOSED (needs key + deployed server) | X-ops 2026-12-01; Team G 0.8.0 |
| L39 | The 0.7.0 sign classifier, +40 reserved-space rules and `notice_for` are in code only: the seed pack is not rebuilt, no `sign_notices` table exists, no UI shows a notice | Users still get no "verify on the sign" warning; K1 numbers describe the code, not the shipped pack | OPEN (owner decision on a 33 MB asset change, K3/K5) | Team K |
| L40 | Six machine translations (es, zh, zh-Hant, fr, ru, ko) have had no native-speaker review; about 880 inventoried strings are still English; Android Auto/Kotlin text, TTS and most settings text are English; RTL languages (ar, ur, yi) are not shipped | Mixed-language screens; possible wrong or awkward wording in safety text | OPEN | Team L |
| L41 | The rule engine imports `core/l10n/curb_l10n.dart` (contract #6 exception) | Engine is no longer I/O-free in the strictest sense; verdicts proven identical across languages by test | OPEN (decision) | Team L, lead |
| L42 | `PackInstaller`, the unified 429 handling, the `CrashLog` queue and quiet-hours-for-prompts are unit-tested with fakes only; a deferred non-urgent quiet-hours alarm can land after the move-by time | Untested on real downloads and devices | OPEN | Teams D, G, H |
| L43 | CI actions are pinned to major tags (`@v4`, `@v2`), not commit SHAs; no GitHub Environment gates the signing secrets; `workflow_dispatch` on any branch can read them | Supply-chain and secret-exposure risk for the signing key | OPEN (owner action) | X-ops |
| L44 | Release tooling builds the source zip from committed HEAD only and only warns when the tree is dirty | A 0.7.0 release built before the commit ships a zip without the release content | OPEN (process: commit first) | X-ops |
| L45 | Kerb lines, the car halo pulse and the Tilt/Drive views have never run on a device; frame time, battery and the OpenFreeMap runtime-layer question are open (23.3 item 5). The beta setting is OFF by default | Possible jank, wrong placement, or a terms issue; dots are unaffected | OPEN | Team M, H |
| L46 | The pack's `bearing_deg` points ACROSS the street to the opposite curb and is NULL for 8,438 of 12,104 Bronx segments; the street direction `axis_deg` exists only in packs built by the 0.8.0 ETL. With the bundled seed pack lacking it (see 24.2) no kerb line is drawn | The marquee map feature shows nothing until the data is rebuilt and the seed revision bumped | OPEN until 24.2 says DONE | Team M, E |
| L47 | Drive view does not follow your heading (no heading feed wired); Tilt/Drive keep the current bearing | Less useful in the car than designed | OPEN | Team M |
| L48 | The sandbox has no way to deploy: no hosted backend exists, no signing key for manifests exists, no Play account is known to exist; `tools/ops/smoke_check.py` is tested against fakes only, never against a real server | "Live" needs the owner steps in 24.1 | OPEN (owner) | lead |
| L49 | Departure ping and block-report lookups were not behind a switch (found by H in 0.8.0) | Fixed in 0.8.1: `shareDepartures`, default OFF, opt-in | CLOSED (0.8.1) | H |

## 17. Decision log (ADR-style)
- **D1 Flutter, not native twice.** One Dart codebase for the engine and UI on Android and iOS; native only for Car App Library, CarPlay, Bluetooth, RTT, widget. Cost: MethodChannel contracts (section 4).
- **D2 Bundled SQLite pack.** Offline-first: curb data is a read-only SQLite file shipped in the APK and updated by manifest/delta. Cost: 34 MB DB, 53 MB APK (A13).
- **D3 No accounts.** Anonymous install token only (hashed server side); vault and vehicle profile stay on device. Cost: no cross-device sync, weak Sybil resistance (L6).
- **D4 Open Data direct from the app.** Closures, plate lookup and 311 status call NYC Open Data (`data.cityofnewyork.us`) key-less from the phone so they work with no backend and no plate ever passes through our server. Cost: dependency on Socrata availability; 6 h cache for closures.
- **D5 Deterministic engine, estimates labelled.** All legal verdicts come from `rule_evaluator.dart` only; likelihood and ticket risk are separate, labelled estimates and never alter a verdict. The engine stays pure (no IO, no clock, no vault).
- **D6 English is authoritative (revised 2026-12-01).** Originally English-only (en-US). The owner brief for 0.7.0 allows machine translations (Claude) of the UI: es, zh-Hans, zh-Hant, fr, ru, ko, default English, `REVIEW_STATUS = machine`, picker note that English governs rules and tickets. The rule engine reads its text through `CurbL10n` (documented purity exception, `tools/audit/engine_import_exceptions.txt`; open decision whether to inject text instead).
- **D7 Self-hosted single-machine backend.** SQLite + one volume; simple and cheap; limits in L7.
- **D8 Pack in git as a plain file for now, no LFS** (section 18).
- **D9 Rejected: live camera feeds** (no sensors, privacy), **crime/video feeds** (off-purpose, privacy-heavy), **paid dispute brokerage** (legal exposure; we prepare evidence only).
- **D10 No LICENSE added by tooling.** Owner decision.
- **D11 Release signing fails closed (2026-12-01).** No silent debug-key fallback: a release build without a key aborts; debug signing needs an explicit flag and is labelled `-debugsigned`; CI fails pushes and manual runs without secrets and verifies the pinned certificate fingerprint. Cost: forks and fresh clones cannot produce a release APK without setting up a key. Caveat: key custody (L32).
- **D12 No dismissal odds (R9) (2026-12-01).** The only public hearing-outcome table (`nc67-uf89`) is unrepresentative (77% of rows lack hearing status; 2016-18 not-guilty share 45.9% vs DOF FY26 24.18% citywide). Showing odds would mislead drivers, so none are shown. Revisit only with a representative source.
- **D13 No ParkMobile (2026-12-01).** NYC's official street-meter app is ParkNYC (Flowbird); ParkMobile is a different service and look-alike store listings are not used. The hand-off only opens the verified store page and copies a zone number when the meter data has a real one. CurbWatch handles no payment.
- **D14 311 and ParkNYC open in the external browser or store only.** The 311 API needs a key we do not have and the report form has no stable deep link, so the app opens the official article page (R8) and never submits a report; no new network hosts are added to the app.
- **D15 App-level encryption for vault photos (2026-12-01).** Photos are AES-256-GCM encrypted with a random key held in the platform secure store. The SQLite DB itself is not encrypted. Cost: text fields and exports stay unencrypted (L29); a cleared Keystore loses photos (L28).
- **D16 Manifest key is pinned at build time, never fetched.** The Dart verifier takes the Ed25519 public key from a compile-time define so a compromised server cannot supply its own key; with no key the app does not verify (L31).
- **D17 Team process (2026-12-01).** Work is split across owned teams with an independent audit team and a countersign rule (section 19).

## 18. Repository custody (audit 2026-12-01)
- Secrets scan, working tree and all 8 commits: no credentials found. `storePassword`/`keyPassword` appear only as `keystoreProperties[...]` lookups in `build.gradle`; `*TOKEN` names are env var references. `key.properties` and `local.properties` exist locally, are git-ignored and never appear in history. No `.jks`, `.env`, `.pem` anywhere.
- `.gitignore` covers `key.properties`, `*.jks`, `*.keystore`, `build/`, `.dart_tool/`, `local.properties`, `__pycache__/`, `.pytest_cache/`, `backend/data/packs/`, `backend/data/*.db`, `.env`.
- Large file: `mobile/assets/db/bronx_curbs_seed.db` 33 MB, three versions in history (git store about 25 MB compressed). Under GitHub's 50 MB warning and 100 MB limit. Decision D8: keep it in git without LFS for now (CI builds the APK from it; LFS needs `lfs: true` in every checkout and has a 1 GB free bandwidth quota). Move to a release asset (the etl-refresh workflow already publishes one) after about five more pack revisions. `.gitattributes` marks `*.db` binary.
- Remote (updated 2026-12-01): `CosmicGrub/bronx-curbwatch` exists and `origin/main` = `5601ced`. The tag `v0.6.0` was NOT accepted by the proxy and exists locally only. Still pending, owner only (admin rights): rulesets on the default branch (block deletion and non-fast-forward) and on tags `v*` (block deletion and update), `delete_branch_on_merge` false, secret scanning and push protection, Actions secrets/variables (section 15). History before this was written: the first attempt failed with an invalid `GH_TOKEN`, nothing was pushed then.
- `tools/release_git.sh` (rewritten by X-F 2026-12-01) assigns every changed or untracked file to exactly one logical commit by path rules, with a catch-all last, so nothing is left over; it is a dry run unless `--apply` is given, scans the files for secret-like names and content before staging, refuses if any secret-like file is tracked or staged, and never pushes. Intermediate commits are grouped by area and are not individually build-verified; only the final tree is. It prints the exact commands for the owner: create `CosmicGrub/bronx-curbwatch`, add `origin`, push `main`, tag `v0.6.0` after the version bump, apply the ruleset protections, refresh the bundle.
- Update 2026-12-01 (F/H): the repository exists on GitHub and `main` through `5601ced` is pushed; the tag push was rejected by the proxy. `release_git.sh` now reads the session trailer from `CURBWATCH_SESSION_URL` (fallback = the 2026-12-01 session), supports `--only area[,area]` for small per-area commits as work lands, and only uses the real clock (it waits for the next second between commits; nothing is back-dated). Post-tag work (Teams L, K, R, F/H) is uncommitted; commit it by area, run `tools/verify_all.sh` first, and never tag before CI is green on that exact SHA.

## 19. Team structure and process
Work on 0.6.0 ran as coordinated agent teams under a shared board (`/home/claude/teamboard/BOARD.md`, outside the repo, not committed). Each team owns files; only the owner edits them; everyone else files a board entry (`[from -> to] file:line, problem, suggested fix, status`) and the owner marks it RESOLVED.

| Team | Role | Owns (main paths) | Status 2026-12-01 |
|---|---|---|---|
| A Discovery | R2, R5, R6 | `core/engine/spot_likelihood.dart`, `destination_ranker.dart`, `core/sync/geosearch.dart`, `reservation_links.dart`, `core/session/arrival_plan.dart`, `discovery_controller.dart`, `features/map/{likelihood_widgets,garage_fallback_card,discovery_panel}.dart` | done, H-signed |
| B Automation | R3, R4, R10 | `core/location/{parking_detector,activity_recognition_service}.dart`, `core/notifications/prompt_notifier.dart`, `core/sync/plate_watch.dart`, `core/session/automation_service.dart`, Android Kotlin receivers | done, H-signed |
| C Tickets | R7, R8, R17, R9 finding | `core/sync/nyc_open_data.dart` additions, vault, payment hand-off, 311, backend report kinds | done, H-signed |
| D Quality | A1-A5, A7, A12, privacy vault | cross-cutting quality pass after C and G; `core/privacy/*`, services split, bootstrap, accessibility | done, one H block resolved; second H re-gate pending |
| E Backend | hardening, deploy, signing server side | `backend/api/hardening.py`, `manifest_signing.py`, `etl/verify_pack.py`, deploy configs, `etl-refresh.yml` | done, H-signed |
| F Docs/Git | the three canonical docs, release script | `docs/*`, `tools/release_git.sh` (README content edited by G) | replaced by X-F, 2026-12-01 |
| G Hardening | client limits, performance | `curbwatch_api.dart` limits, manifest verification, map redraw, panel layout, ranker vault snapshot, speed feed, R8 rules, README | done, H-signed |
| H Audit | independent verification | `tools/verify_all.sh`, `tools/audit/*`; writes no features | standing |
| S Settings | settings hub | `core/settings/*`, `features/settings/*` | RUNNING, PENDING |
| L Localisation | i18n | `tools/i18n/*`, ARB files | RUNNING, PENDING |
| X squad | one cross-functional expert per team (X-A to X-H, X-S and X-L queued) | audit and fix across any team's files that are not owned by a running team | standing |

**Gates** (`tools/verify_all.sh`, owned by H; `--quick` runs static gates only): analyze clean; full Dart tests; backend pytest; secrets scan of the tree and all history; forbidden-hosts scan (exceptions documented in `tools/audit/host_exceptions.txt`); English-only/localisation scan; plate and location privacy greps; exactly three canonical docs with PDFs not older than the `.md`; no key/jks/build output tracked or staged; release signing fails closed; pubspec vs CHANGELOG version; cross-team consistency (channel names, manifest/Kotlin/proguard names, setting keys, evaluator purity, Flutter floor).

**Countersign rule.** No work enters integration, the release build or a commit without `H-SIGNED <team> <date> <evidence>` on the board. The author of a change never signs off their own change. Team H can mark any team's work BLOCKED (for example B and D were blocked and fixed this cycle; F was blocked for stale PDFs and placeholders).

**Peer review pairs.** A reviews B and B reviews A; C reviews E and E reviews C; G reviews D and D reviews G; F (now X-F) reviews doc accuracy against H's evidence. Disputes go on the board as `[X -> Y]` and the lead decides. Silent edits to files you do not own are not allowed.

**Cross-team contracts** (verified by H on 2026-12-01): (1) client versus server limits, 429/413 handled without retry storms; (2) notification payloads open the right screen and session source `motion` is handled; (3) the evaluation snapshot change is additive, one vault read per call; (4) report kinds identical in backend, app labels and inspector; (5) privacy: plates go only to `data.cityofnewyork.us`, location stays on device except tile views, address search text (Planning Labs Geosearch), reservation links you tap (lat/lng in the URL) and, only when a server is configured, segment ids on curb inspection and a departure ping at session end (opt-in since 0.8.1: Settings > Privacy, default off; see docs/PRIVACY_POLICY.md), no free text sent to CurbWatch; (6) English only and the rule engine stays pure.

**Team X rules.** Fix authority over any file whose owning team is not running; for files owned by a running team (S, L) log a board request. Every fix needs a regression test, a board entry and green analyze and tests; X experts never sign their own fixes (H re-gates); product decisions go to the lead; X experts make no commits or builds, only X-F edits docs and only X-E touches signing files.

**Documentation process (standing rule).** Exactly three canonical docs, amended in place and never duplicated: `docs/MASTERFILE.md`, `docs/CHANGELOG.md`, `docs/curbwatch-architecture.svg`. PDFs of the two `.md` files are regenerated into `docs/` and `/home/claude/out/` after every edit. Every claim is checked against code or test output; anything unchecked is labelled. Mirroring to Drive and memory happens only when the owner or lead says so.

## 20. Architecture (0.6.0 module map)
Diagram: `curbwatch-architecture.svg` (v0.6.0 labels; dashed boxes are pending or planned). New in 0.6.0, by area (paths under `mobile/lib/` unless noted):
- **Discovery (A):** `core/engine/spot_likelihood.dart`, `destination_ranker.dart`; `core/sync/geosearch.dart`, `reservation_links.dart`; `core/session/arrival_plan.dart`, `discovery_controller.dart`; `features/map/likelihood_widgets.dart`, `garage_fallback_card.dart`, `discovery_panel.dart`.
- **Automation (B):** `core/location/parking_detector.dart`, `activity_recognition_service.dart`, `speed_feed.dart` (G); `core/notifications/prompt_notifier.dart`; `core/session/automation_service.dart`; `core/sync/plate_watch.dart`; `features/settings/automation_settings_section.dart`; Android `ActivityTransitionReceiver.kt`, `ActivityBootReceiver`.
- **Tickets and 311 (C):** `core/sync/nyc_open_data.dart` (`lookup311`), `core/models/sr311.dart`, `core/storage/sr311_store.dart`, `features/map/pay_for_parking.dart`, `report_311_sheet.dart`, `features/vault/sr311_tracker_screen.dart`; backend report kind `rule_wrong` and `/v1/reports/flagged`.
- **Privacy vault (D):** `core/privacy/photo_vault.dart`, `secure_image.dart`, `data_export.dart`, `data_wipe.dart`, `privacy_source.dart`, `temp_exports.dart`; `core/diagnostics/safe_error.dart` (B) scrubs plates from logs; `features/settings/privacy_section.dart`.
- **Quality (D):** `core/session/closures_service.dart`, `community_reports_service.dart`, `pack_sync_service.dart`, `paper_sign_rules.dart`, `map_extras.dart`; `core/app_bootstrap.dart`, `app_bootstrap_native.dart`; `features/map/verdict_hero.dart`, `nearby_list_sheet.dart`.
- **Hardening (G, E):** `core/sync/curbwatch_api.dart` (429/Retry-After, blocked-until), `core/sync/manifest_signature.dart`, `core/util/coalescing_runner.dart`, `bounded_map.dart`, `features/map/map_overlay_layout.dart`; backend `api/hardening.py`, `api/manifest_signing.py`, `etl/verify_pack.py`, `fly.toml`, `render.yaml`, `Dockerfile`, `.github/workflows/etl-refresh.yml`.
- **Signing:** `mobile/android/app/build.gradle` (fail-closed), `tools/signing/{README.md,release-cert.sha256,verify_apk.sh}`, `.github/workflows/build.yml` (secrets, pinned-certificate check, `ios-build`).
- **Settings hub (S):** `core/settings/*`, `features/settings/settings_hub.dart`, `settings_registry.dart`, `settings_widgets.dart`; shipped in 0.6.0 (H-SIGNED S 2026-12-01).
- **i18n (L; in the 0.7.0 tree, `d270d6b`):** six machine-translated languages, 308 ARB keys, `language_picker.dart`, Android `values-*` strings for the launcher label and widget description only (details: CHANGELOG "Unreleased 0.7.0"). History: v0.6.0 ships `tools/i18n/*` and the locale registry with English only. The working tree after the tag (uncommitted) adds `mobile/lib/l10n/app_{en,es,zh,zh_Hant}.arb`, `language_picker.dart`, Android `values-*` strings and makes `rule_evaluator.dart` import `core/l10n/curb_l10n.dart` (engine purity exception, section 22 item 2).
- **Process tooling:** `tools/verify_all.sh` (`--quick` / `--ci`), `tools/audit/{host_exceptions.txt,engine_import_exceptions.txt,counts.sh,build_docs_pdf.sh}`, `tools/release_git.sh` (`--only`), `.github/workflows/build.yml` job `gates`.

## 21. Post-ship findings for 0.6.0 (2026-12-01; amended in place)
Full text with run ids: `CHANGELOG.md` 0.6.0 "Post-ship findings". Summary of what a new session must know:
- **CI has never been green.** v0.5.0 push: `invalid source release: 21` (Java 17 vs AGP 9). v0.6.0 (`db0446a`): `flutter test` failed in `android-apk` (About version test), skipping the APK build, pinned-certificate check and the emulator smoke test. Fix commit `5601ced`: `android-apk` fails at `flutter analyze` because `settings_registry.dart` (swept in with Team L's unfinished edits) imports the untracked `language_picker.dart`. `ios-build` failed at `pod install` on both runs (iOS 15.5 for `google_mlkit_commons`). `backend` and `web-preview` are green.
- **The About screen of the 0.6.0 APK said 0.5.0** (`kAppVersionName` not bumped). Fixed in `5601ced`; the gate now compares pubspec, CHANGELOG top entry, `kAppVersionName`/`kAppBuildNumber` and the Masterfile header.
- **Tag `v0.6.0` (= `db0446a`) is local only**: the proxy rejected the tag push. The tag also predates the About fix, and the pre-tag gate run (578 Dart tests, 70 pytest) was taken before the version bump. Owner decision: move the tag after a green run, or ship 0.6.1 / 0.7.0.
- **Pending in the working tree, not committed:** Team K sign classification and widget deadline fixes (K1, K6; the seed pack is not rebuilt); Team L localisation; Team R pipeline changes; F/H changes below.
- **F/H changes (this pass, uncommitted):** `gates` CI job running `tools/verify_all.sh --ci`; Flutter pinned to 3.50.1 with pub/Gradle caches; `ios-build` non-blocking, with `mobile/ios/Podfile` and deployment target 15.5 (never run on a Mac); PDF content check (`tools/audit/build_docs_pdf.sh`); version-agreement, engine-import-purity, placeholder and reported-counts gates (`tools/audit/counts.sh`); `release_git.sh` trailer from `CURBWATCH_SESSION_URL`, `--only`, real-clock commits.
- **What CI still needs from the owner:** commit or remove `language_picker.dart` and the settings/l10n work (lead + Team L); GitHub secrets `ANDROID_KEYSTORE_BASE64`, `_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` (a push to `main` fails closed without them, by design) and a keystore the owner generated and backed up (the pinned certificate is from a sandbox key, L32); variables `CURBWATCH_API` and `CURBWATCH_MANIFEST_PUBKEY` (empty means manifest verification is OFF, L31); branch and tag protection rulesets; a decision on the tag; a Mac for `ios-build` and CarPlay.

## 22. v0.7.0 roadmap candidates (ranked master list)
Merged on 2026-12-01 from the team retrospectives in `/home/claude/teamboard/RETRO/` (A_B, C_E, D_G_S, F_H_X, K, R; no L file existed when this was written). Ranked by value: user safety and trust first, then release reliability, then reach. Source codes are file and proposal number (for example "C_E P2"). Effort: S up to 2 days, M about a week, L more than a week. "Owner needed" = needs the project owner (account, money, key, device, or a product decision). Owner team = the team that would do the work. Nothing here is committed to a version; the lead picks the cut.

| Rank | Candidate | Source | Owner team | Effort | Owner needed |
|---|---|---|---|---|---|
| 1 | Get GitHub CI green on one SHA and make "green CI on the exact tagged SHA" a hard release precondition (commit or drop `language_picker.dart`, version test reads pubspec, `android-apk` and `android-smoke` run once, `build_release.sh` checks `gh run` for the SHA) | F_H_X P1 | F/H, R, L | S | Yes: tag decision, signing secrets |
| 2 | Build releases from a clean worktree of the tag, never the shared tree; decide engine purity vs Team L citations (inject a citations object into `evaluateSegment`, or accept the l10n import; gate currently carries a visible exception) | F_H_X P6 | R, L, H | S | Yes: product decision on 0.6.x vs 0.7.0 for the l10n work |
| 3 | Go-live checklist and smoke script: deploy backend (Fly or Render), generate manifest key, set `CURBWATCH_API` and `CURBWATCH_MANIFEST_PUBKEY` (closes L3/L4/L31) | C_E P2, F_H_X P14 | E | S plus owner time | Yes: hosting account, money, key |
| 4 | Pin the manifest key and fail closed in release builds; sign the overrides payload; add `valid_until` and `serial` to signed documents | D_G_S P1, C_E P1 | G, E | S + M | Yes: key generation and custody |
| 5 | Safe pack install: integrity check, schema compatibility, atomic swap with rollback, monotonic `built_at` rule | D_G_S P4, C_E P3 | G, D, E | M | No |
| 6 | Release checklist as code with an evidence manifest; the tag is created by the script after evidence passes (clean tree, HEAD == origin, versions agree, CI green on SHA, pinned cert, key vars non-empty, permission diff) | F_H_X P5, R 7 | R, H | M | Signed tags need the owner's key |
| 7 | Emulator and device test plan, then run it: `integration_test` on an API 34 emulator in CI (cold start, offline pack, verdict, export/delete, vault encrypted at rest), API 26/36 matrix, real-device tiers (activity recognition, TalkBack, Doze, 16 KB page size) | R 1, F_H_X P11 | R, H, D | L | Yes: phone, car or head unit for the drive test |
| 8 | Own release keystore, Play App Signing (upload key), update `release-cert.sha256`; back the key up | R 2, F_H_X section 5 | R | S to M | Yes: Play Console account, key custody |
| 9 | Dead-process wake for "Park here?" (generic notification first, headless verdict later) so automation works when the app is not running | A_B P1 | B | M to L | Device run needed |
| 10 | Generated, gated documentation facts: counts (`counts.sh`, done for README), permission list, host list, setting keys, report kinds; link and SVG-tag checks | F_H_X P4, C_E P15 | F/H | M | No |
| 11 | Per-block "some signs here are unreadable, verify on the sign" notice end to end (`sign_notices` table, reader, one line in the verdict hero, ARB strings); 331 of 13,402 blocks | K 1, A12 | K, E, A, L | M | No |
| 12 | Rebuild and ship the pack with the K1 rules (+40 rules): live ETL, `add_ticket_risk.py`, bump `bundledSeedRevision`, re-gate | K 2 (GAPS K3) | E, K | S | Yes: approval for a 33 MB asset change |
| 13 | Privacy regression suite with canaries (plate and coordinate canaries through every sink; runtime host allowlist from `host_exceptions.txt`; lint against `$e` in CrashLog calls) | F_H_X P10 | D, H | M | No (device part: emulator plan) |
| 14 | Test hygiene: per-test timeouts, hang watchdog and orphan reaper, bounded loops, fake clocks, coverage ratchet per directory, flake log, consolidate `x*_` tests | F_H_X P12, D_G_S P15, A_B P12 | H, D | S to M | No |
| 15 | Quiet hours: clamp deferred non-urgent alarms so the evening-before reminder cannot land after the move-by time; opt-in for prompts | D_G_S P12 | S, B | S | No |
| 16 | Generate the version string from pubspec (single source) so About can never drift | D_G_S P3 | R, S | S | No |
| 17 | CrashLog: serialised append sink with rotation instead of read-modify-write | D_G_S P2 | D | S | No |
| 18 | ETL time bombs and drift ratchet: fiscal-year dataset, window, schema-drift canary, min-count gates | C_E P4 | E | M | Optional: Socrata app token |
| 19 | Branch and tag protection, CODEOWNERS, release Environment with reviewer, Dependabot, secret scanning and push protection | F_H_X P3 | F/H | S | Yes: repo admin |
| 20 | Permission allowlist gate (`tools/audit/permissions.txt`) and a decision on `FOREGROUND_SERVICE*` and `ACTIVITY_RECOGNITION` (remove, or declare in the store form) | F_H_X P16, R 8 | R, H, B | S | Yes: product decision |
| 21 | Utility-based destination ranking with a real candidate set and `ruleCount` wired in | A_B P2 | A | S to M | No |
| 22 | Detector scenario lab (trace replay, persisted state, debug injector) and false-positive suppression (bus riders, rideshare, drop-offs) | A_B P3, P4 | B | M | Field data later |
| 23 | Adversarial verification: Hypothesis and seeded property tests, parser fuzz corpus from real sign texts, nightly mutation tests on the engine, `manifest_signature` and `hardening.py` | F_H_X P9 | H | L | No |
| 24 | Supply chain: SHA-pinned actions, hashed Python lockfile, Gradle dependency verification, SBOMs, `pip-audit`/OSV scan, container hygiene | F_H_X P7, C_E P16 | H, E | M | Yes: enable dependency graph or advanced security |
| 25 | Finish CI pinning: one versions file for Flutter, Java, Python, Gradle, build-tools, NDK; test machine reports as artifacts | F_H_X P8 | H | S | No (Flutter pin and caches done) |
| 26 | Reproducible builds (pinned image, lockfiles, `SOURCE_DATE_EPOCH`, build twice and compare) | R 4 | R | M | No |
| 27 | Observability: business gauges, upstream health, safe `/readyz`, one external probe | C_E P5 | E | S to M | Optional: probe account |
| 28 | Close the report loop: review queue for `/v1/reports/flagged`, better confirmation rule, weekly flagged-blocks report (human in the loop, never auto-changes rules) | C_E P6, K 7 | E, K | M | Yes: product decision, hosted backend |
| 29 | One Socrata client with typed errors, app token, POST or short-URL hygiene for plate and 311 paths | C_E P9 | C | S to M | Yes: app token, and whether embedding it is acceptable |
| 30 | Plate watch typed errors and escalation alerts; poll saved 311 requests and notify on status change | A_B P7, C_E P12 | B, C | S to M | No |
| 31 | Calendar-month support (schema v4 `months_mask`) for seasonal signs (about 50 farmers-market signs unstorable, 25 year-round) | K 3 (GAPS K2, K4) | K, E, A | L | Yes: schema decision |
| 32 | Widget refresh when a rule window starts; Gradle `compileDebugKotlin` gate (`--no-daemon`) for the Kotlin never compiled by Gradle | K 4, K 5 (GAPS K7, K8) | K, B, R | M and S | No (quiet machine) |
| 33 | Shrink the 54 MB APK: compress the seed DB and the pack in transit, replace the fake delta with a content diff | R 5, C_E P7 | R, E | M | No |
| 34 | Produce an AAB; Play listing, data-safety form, permission declarations | R 3 | R | S | Yes: Play Console |
| 35 | Self-hosted distribution with a signature-checked `latest.json` and an in-app update prompt | R 6 | R, E | M | Yes: static host |
| 36 | Map accessibility beyond the FAB: semantic curb list overlay, larger tap targets | D_G_S P10 | D, S, L | M | Yes: TalkBack on a device |
| 37 | Incremental map rendering (diff, batch, no clear-all) | D_G_S P5 | G | M to L | Device run |
| 38 | Unify 429/4xx handling in `curbwatch_api.dart` with deterministic tests | D_G_S P11 | G | S to M | No |
| 39 | Overlay layout with logical directions, text-scale-aware fractions, wide screens (RTL) | D_G_S P17 | G, L | M | No |
| 40 | Likelihood fed by the departure pulse; local outcome feedback and calibration | A_B P5, P6 | A | M | Needs hosted backend for the pulse |
| 41 | Network-aware walk estimate (barriers) | A_B P8 | A, E | L | No (pack bump) |
| 42 | End-of-session and re-park chaining; verify and harden garage fallback and deep links; battery budget and "automation health" panel | A_B P9, P10, P11 | B, A | S to M | No |
| 43 | Ticket-risk at block level with day-of-week; honest citywide dismissal share by code (never personal odds); vault integrity and recovery; ParkNYC hand-off that opens the installed app | C_E P11, P10, P13, P14 | C, D | M to L | Yes: wording and key-backup decisions |
| 44 | Structural: settings schema as data, DI for presentation settings, thin `SessionController` facade, isolate-offloaded nearby evaluation, encrypt the rest of the local store, customisation upgrades | D_G_S P6 to P9, P13, P14 | S, D, G | L | No |
| 45 | Backend and ETL assurance: contract tests in docker-compose, schemathesis, k6 smoke, staging deploy, weekly `etl-refresh` dry run, corpus tests | F_H_X P14, C_E P17 | E, H | M | Yes: staging account, Socrata token |
| 46 | `release-readiness` CI job that prints which owner-only items are unset (key vars, secrets, API URL, pinned cert vs key) | F_H_X P15 | H | S | No |
| 47 | Git custody: one PR per verified work item, `H-Signed-By` trailer, signed annotated tags; retire batch commits (keep `release_git.sh --only` for transitions) | F_H_X P13 | F/H | M | Yes: signing key |
| 48 | Crash symbolication path (mapping ships with each release; collector choice) | R 9 | R | M | Yes: collector choice and privacy review |
| 49 | Weather and emergency ASP suspensions via the 311 API behind the hosted backend | K 6 (GAPS K9) | E, K | M | Yes: api-portal.nyc.gov key, hosted backend |
| 50 | Legal check of statute citations, fines and DOF clocks (L11); SpotHero prefill parameters (L15) | K 13, K 14 | owner | S | Yes: legal review, vendor doc |

Status after HEAD `d270d6b` and the X-ops audit (2026-12-01), by rank: **4** sign-the-overrides done server side (serial, valid_until, signature), app-side verification and key pinning not done (L38, L31); **5** PackInstaller done (unit-tested with fakes); **11** classifier in code, notice not built (L39); **12** pack not rebuilt; **15** prompts opt-in done, clamp of deferred alarms not done; **16** About-version test exists (`about_version_test.dart`), single-source generation not verified here; **17** CrashLog queue done; **18** ETL time bombs partly done (fiscal-year window, thin-data and truncation guards, pack verification); **27** `/readyz` is read-only and cached; **38** 429 handling unified; **24** actions still pinned to major tags only (L43); **1, 2, 3, 6, 7, 8, 9** untouched.

> Standing rule (2026-12-01): every build adds a plain-language entry to `mobile/lib/core/release/release_notes.dart` (in-app What's new) before it is built; a test and a gate enforce it.

## 23. Map experience roadmap (Team M; scoped 2026-11-30)

Goal: a map that feels alive and intuitive (2D polish, 2.5D tilt, motion, gestures) without hurting the parts that matter: the verdict is readable at a glance, it works with reduce-motion and TalkBack, it does not drain the battery, and it adds no new network hosts.

### 23.1 Starting point (read from code, 2026-11-30)
- `maplibre_gl` 0.28.1 on the OpenFreeMap `liberty` vector style (`bronx_map_screen.dart`). Every segment is its own circle annotation; `_redrawNow` clears and re-adds all dots, extras, session pin and zone fills on each refresh. There are no lines, no tilt (no pitch use anywhere), no animation except `animateCamera` for recentring (skipped under reduce-motion).
- Data already available per segment: centre lat/lng, `bearing_deg`, `length_ft` (curb_segments). A curb-aligned line can be derived with no new data (`experience/curb_line_geometry.dart`, tested).
- Tiles come from the network: the map background is not offline-first even though rules are. Attribution already shown.

### 23.2 Scope (tiers, in build order)
| Tier | What the user gets | Technical move | Effort | Depends on |
|---|---|---|---|---|
| M0 Foundation | Same look, much smoother pan/zoom and updates | Replace per-dot annotations with one GeoJSON source and style layers (circle, line, fill, symbol) using data-driven expressions; update with one `setGeoJsonSource` call; keep annotation path behind a setting as fallback | L | none; gates everything below |
| M1 2D polish | Coloured kerb lines (not just dots), pulsing ring on your car / destination / selected spot, verdict colour cross-fade, animated dashed route to the chosen spot, countdown ring on the car marker, day/night map style | Line layer from `curbLine`; paint-property updates from a throttled ticker (`MapMotionSpec`, 24 fps cap, stops when idle or backgrounded) | M | M0 |
| M2 2.5D | One "view" button: Flat, Tilt 45 deg, Drive 58 deg heading-up; optional 3D buildings; optional likelihood columns (fill-extrusion hex bins whose height is the spot score) | Camera presets (`map_camera_presets.dart`); `fill-extrusion` layer from generated polygons; building extrusion only if the style exposes a building layer (to be checked at runtime with the layer list) | M | M0 |
| M3 Gestures | Long-press anywhere = "what if I park here?" verdict card at the chosen arrival time; time scrubber (drag along the bottom handle, map recolours live, haptic tick when a verdict flips); press-and-hold a dot = quick bubble; two-finger tilt and rotate; double-tap-drag zoom | Native gesture flags plus our handlers; scrub calls the existing evaluator at the scrubbed time (pure engine, no new data) | M | M0 (scrub needs fast recolour) |
| M4 Illustrated 3D-style art | Isometric-looking meter, hydrant, garage and car icons, heading cone on your position | Pre-rendered image sprites registered as style images (symbol layer). NOT real 3D models | S-M | M1 |

Out of scope / not feasible with this plugin: true 3D models (glTF cars) and custom shader layers: `maplibre_gl` for Flutter does not expose custom layers. Would need a native view or a different SDK: a separate decision.

### 23.3 Constraints that decide the design
1. Reduce-motion (the app setting and the OS flag) disables every animation and gesture-driven transition (duration 0); the information must be identical without motion. Tested in the scaffold (`MapMotionSpec.pulse`, `MapCameraPresets.durationMs`).
2. Accessibility: nothing is map-only. The nearby list and the verdict hero stay the accessible path; scrub and long-press need button equivalents ("Check this spot", arrival-time stepper).
3. Colour is never the only signal (existing icon shapes per verdict stay on lines and columns).
4. Battery and heat: looping animations only while the map is visible and interacting; cap 24 fps; stop after 6 s idle. Budget to be measured on a phone (target: no sustained frame time above 16 ms on a mid-range Android at 400 visible segments). Not measured yet.
5. OpenFreeMap terms (quick start page, read 2026-11-30): max 4 parallel tile requests, a unique User-Agent, and a customised style must be hosted by us, not loaded from OpenFreeMap. So we do NOT edit their style JSON; extra layers are added at runtime on top of it. Whether runtime layers count as a customised style is unconfirmed: ask info@openfreemap.org before shipping M1+. A self-hosted style or tile source would add a host (needs `host_exceptions.txt` entry and an owner decision).
6. Privacy invariants unchanged: scrub and long-press evaluate on-device; no location leaves the phone; no new data collection.
7. English-authoritative, machine translations flagged: every new label goes through the ARB pipeline.

### 23.4 Scale and sequencing
- v0.8.0: M0 (foundation) behind a setting, plus M1 kerb lines and pulses. v0.9.0: M2 and M3. M4 whenever art is ready. Each step ships behind a "Map experience" setting (default off until measured on a device) so the verdict map never regresses.
- Team ownership: M (map experience) owns `features/map/experience/*` and the layer code; A reviews arrival-time logic for the scrubber; D/G review performance and tests; S adds the settings; L translates labels; H gates; R builds; K checks the widget/car surfaces still agree with the map.

### 23.5 Script (acceptance checks, in order)
1. Unit: `curbLine` geometry, presets, motion spec (done: `test/map_experience/`, 8 tests).
2. Unit: GeoJSON builder produces identical verdict colours to the current dot colours for the same evaluation (golden data from the test fixtures).
3. Widget: fake map controller records calls; one redraw issues one source update, not N annotation calls; reduce-motion issues zero ticker callbacks.
4. Device (owner phone or emulator, not yet possible here): pan/zoom at 400 and 1500 segments, tilt on/off, TalkBack walk-through, 10-minute battery delta with animations on.
5. Gate: `tools/verify_all.sh` plus a new map-experience check (no new hosts, no animation code path without a reduce-motion guard).

### 23.6 Scaffold delivered (2026-11-30, uncommitted, not wired into the screen)
`mobile/lib/features/map/experience/`: `curb_line_geometry.dart` (centre+bearing+length to a kerb-side line, clamps and rejects bad rows), `map_camera_presets.dart` (Flat/Tilt/Drive, reduce-motion duration), `map_motion_spec.dart` (fps cap, pulse wave). Tests: `test/map_experience/map_experience_test.dart` (8, passing). Nothing here has been seen on a phone and no screen uses it yet.

### 23.7 Status after 0.8.0 and a data finding (2026-12-01)
Day and night mode shipped in 0.8.0: Settings > Theme > "Day and night" (sunrise/sunset computed on the phone by `core/theme/sun.dart` for the Bronx), basemap switch (OpenFreeMap liberty/dark), map theme button. Default theme stays Dark. Not checked on a device: Android Auto, widget colours, status-bar icon contrast.
- Wired: M0/M1 as a beta setting (`kerb_renderer.dart`: one GeoJSON source of lines, a casing layer, a verdict-colour layer, a car halo circle layer; pulse via `setLayerProperties` at at most 24 fps for 6 s bursts) and the Flat/Tilt/Drive button. Dots remain the tap targets: feature taps on a line layer return the feature id, not our segment id, so tap-on-line needs `promoteId` work first (not done). Not done: M2 3D buildings and likelihood columns, M3 gestures (time scrubber, long-press "what if"), M4 art. Plugin facts checked on 2026-12-01 against the `maplibre_gl` docs: GeoJSON, line, circle, fill, fill-extrusion and heatmap layers exist on Android, iOS and web; `setGeoJsonSource` replaces data; `setLayerProperties` updates paint.
- **Finding (changes the plan):** the scaffold assumed `bearing_deg` is a street direction. In the pack it is the bearing from a segment's centre to the OPPOSITE segment's centre (`ingest_and_parse.py`: `bearing_deg(seg, opposite)`); the two points are 0 to 17 m apart in sampled rows and sometimes identical (stored 0.0); and 8,438 of 12,104 rows have no opposite. A segment's centre is the mean of its sign positions. So the true street direction must be computed from those sign positions: done in the ETL as `axis_deg` (farthest-apart pair, at least 60 ft, otherwise NULL), which also bounds how many blocks can ever get a line (single-sign blocks get none). Coverage on a real rebuild is recorded in 24.2.
- Next map steps (v0.9.0): tap-on-line via `promoteId`, time scrubber (M3), likelihood columns and optional 3D buildings (M2, only if the style exposes a building layer), heading feed for Drive view, golden test that line colour equals dot colour for the same evaluation, then a device pass (owner) before the setting's default changes.

## 24. Go-live plan (researched 2026-12-01)
"Live" here means: strangers can install it from Google Play, it gets correct data, and you find out when it breaks. Today the app is a sideloadable APK that works offline from a bundled pack; nothing below has been done by the sandbox except where marked.

### 24.1 Gates, in order (owner steps are marked OWNER)
| # | Gate | What exactly | Who | Evidence/limit |
|---|---|---|---|---|
| 1 | **Device dogfood** | Install the arm64 APK; use it for real parking for 7 days; log every wrong verdict with the segment and a photo of the sign (Settings > Share diagnostic log) | OWNER | No device test exists. Everything else is built on unverified behaviour |
| 2 | **Own signing key + Play App Signing** | Generate your own upload key; update `tools/signing/release-cert.sha256`; add the four GitHub secrets and two variables (`tools/signing/README.md`); use a GitHub Environment with a required reviewer; apply branch/tag protections and secret scanning | OWNER | L32, L34, L43 |
| 3 | **Data rebuild** | ETL run, add ticket risk, verify the pack, bump `bundledSeedRevision` (24.2) | sandbox + OWNER schedule | Upstream datasets can be down (24.2) |
| 4 | **Deploy the backend** | `backend/fly.toml` and `render.yaml` exist. Fly.io has no free tier in 2026 (pay per second): a shared-cpu-1x 256 MB machine running all month is about $2, a 1 GB volume $0.15, a dedicated IPv4 $2, per third-party 2026 price write-ups checked against fly.io/docs/pricing (prices vary by region; confirm on the page before you commit). Set `CURBWATCH_MANIFEST_SIGNING_KEY` (`python -m api.manifest_signing keygen`), `CURBWATCH_TRUST_PROXY=1`, `CURBWATCH_REQUIRED_PACKS=B`, a volume for `/data`, `NWS_USER_AGENT` with your contact; upload the verified pack | OWNER (account, card) | No account exists; the sandbox cannot deploy |
| 5 | **Pin the keys in the build** | Build with `--dart-define=CURBWATCH_API=https://...` and `--dart-define=CURBWATCH_MANIFEST_PUBKEY=<public key>`; from then the 0.8.0 freshness check is live | sandbox after 4 | Without it nothing is verified (L31, L38) |
| 6 | **Monitoring** | Run `tools/ops/smoke_check.py --base-url ... --pubkey ... --state ...` every 5 minutes from any scheduler (cron, a GitHub Actions schedule, an uptime service); alert on exit 1. Also watch `/metrics` | OWNER (alert channel) | Tool tested against fakes only |
| 7 | **Privacy and store listing** | Host `docs/PRIVACY_POLICY.md` (after your review) at a public URL; fill the Play Data safety form (it is required for apps on closed, open and production tracks; internal testing alone is exempt); content rating; app category; screenshots; short and full description; support email | OWNER | Form answers must match the policy: location processed on device, plate sent to NYC Open Data, no ads/analytics; answer the form from `docs/PRIVACY_POLICY.md` and the manifest permissions |
| 8 | **Closed test, then production** | If your Play developer account is a PERSONAL account created after 13 Nov 2023: run a closed test with at least 12 testers opted in continuously for the last 14 days before you can apply for production (Google Play Help, "App testing requirements for new personal developer accounts"). Organization accounts are exempt. Start the closed test the day gate 1 passes, because the 14 days cannot be compressed | OWNER | Testers must install through Play, not sideload |
| 9 | **Permission review** | Play reviews sensitive permissions: background location, activity recognition, exact alarms, Bluetooth, camera. Prepare the in-app disclosure text and a short video of each opt-in; remove unused ones (`FOREGROUND_SERVICE*` from workmanager awaits your decision) | OWNER + sandbox | Declarations are per-permission in Play Console |
| 10 | **Liability copy** | Keep "verdicts are an aid; read the posted sign" visible (policy has it; verdict card to confirm on device). Unparsed signs already say "verify on sign" in the data once the pack is rebuilt and a UI line exists (L39) | lead | Not legal advice |

### 24.2 Data rebuild status (this build)
- 2026-12-01: ETL started against NYC Open Data; the sign dataset downloaded (59,861 usable of 69,043 rows) but the garages dataset (`w7w3-xahh`, DCWP licences) answered 503 on every request including a one-row probe, so the build stopped (the ETL fails loudly by design rather than ship a pack with missing layers). A retry loop was left running; the result is recorded below by the build step that follows. **If this paragraph still says "NOT DONE", the shipped 0.8.0 APK carries the old seed pack: no kerb lines (L46), and K's +40 reserved-space rules and sign classes are not in the app (L39).**
- RESULT (2026-12-01, retry): the ETL completed against live NYC Open Data (signs 59,861 usable, garages 232 rows live; the `--reuse-garages-from` fallback was not needed). `curb_segments` = 12,104 rows, of which 9,695 (80%) now have `axis_deg`. The ticket-risk step failed twice on NYC Open Data 503s, so `ticket_risk` (20,534 rows) and `street_risk` (839 rows) were copied unchanged from the previous pack (same 2026-07-01..2026-12-01 window, keyed by street name, segment count unchanged); they are NOT refreshed. `verify_pack` OK. Seed revision `5-live-bronx-axis-2026-12-01`. Repeat `etl.add_ticket_risk` when the portal is stable.

### 24.3 Beyond "live": enhancement backlog, ranked
1. Wrong-verdict report in one tap (segment id + fixed category + install id; server endpoint exists; app UI exists in the inspector): put its flagged list (`/v1/reports/flagged`) in front of a human each week (L36). This is the cheapest real-world accuracy signal.
2. Sign-photo OCR check against the verdict (the 7-point audit exists for tickets; extend to signs).
3. Push for emergency suspensions (snow, water main) from the backend through a notification channel the user opts into; needs a hosted server and Play-compliant background rules.
4. Offline map tiles (OpenFreeMap allows offline downloads of up to 3,000 tiles and 50 MB per download with at most 4 parallel requests and a unique User-Agent; a Bronx area pack must be sized and tested).
5. Other boroughs: the ETL is parameterised (`--borough`); each needs its own verification and pack size check.
6. Native-speaker review of the six machine translations; add Arabic and other RTL languages only after layout work.
7. iOS/CarPlay: needs a Mac and an Apple developer account; the Swift sources have never compiled.

## 25. Next steps after 0.8.0
1. OWNER: install the arm64 APK from this build and report (gate 1). 2. OWNER: decisions in 24.1 gates 2, 4, 7, 8. 3. Sandbox, after gate 4: pin keys and API, rebuild data, device-independent soak with `smoke_check.py`. 4. v0.9.0: M2/M3 map work and the one-tap report flow polish.

### 25.1 Photo geotags: what was built and what is next (2026-12-01, 0.9.0)
Built: on-phone geotag for camera-taken vault photos (CHANGELOG 0.9.0). Built in 0.9.2: (1) "Photo of my spot" (new vault kind, no OCR gate, tied to the parking session, shown on the parked card). Next, in order: (1) show it again after a re-open or on a return-to-car reminder; (2) show a photo's place on the map (needs a map focus API on `BronxMapScreen`); (3) strip or verify EXIF on export; (4) shared database contribution, only as an explicit per-photo opt-in that sends the curb block id and a fixed category (never the image, raw coordinates or free text), after a hosted server exists and Play Data Safety is updated. Item 4 changes the privacy promise from "stays on your phone" to "stays unless you choose to share"; decide before building.

## 26. Geotag intelligence roadmap (2026-12-01, requested by owner; ideas only, nothing here is built)
Audit basis: modules that already use position are `positioning_fusion_engine`, `parking_detector`, `bluetooth_auto_pin_service`, `activity_recognition_service`, `meter_drift_guard`, `speed_feed`, `spot_likelihood`, `destination_ranker`, `closures_service`, `community_reports_service`, `alarm_scheduler`, `automotive_bridge`, `report_311_sheet`, the vault (receipts, summonses, paper signs, 0.9.0 photo geotags, 0.9.2 spot photos) and the map. Block ids and the `axis_deg` curb axis (9,695 of 12,104 segments) are the join keys.

**A. Parking memory and return.** (1) Walk-back guidance: distance and direction to the car, "your car is N min away" when you leave a place, with the spot photo; also on Android Auto/CarPlay. (2) Prompt for a spot photo right after an auto-detected park (one tap, quiet notifier). (3) Garage notes (level, landmark) stored with the geotag.
**B. Evidence and tickets.** (4) Evidence snapshot at park time: place, accuracy, time, verdict and the rule text in force, saved to the vault. (5) Ticket-to-session match: compare a summons' issue time and block with the session record, so a dispute packet can show where the car was. (6) Geotagged sign photos as dispute evidence (missing, obscured or different sign), exported with time and accuracy. (7) Receipt place check against the meter zone (builds on `meter_drift_guard`): flag a receipt bought in a different zone from the one parked in.
**C. Rule accuracy.** (8) Sign photo vs data: OCR text from a geotagged sign compared with the block's stored rules, shown as "this sign disagrees with the data" (local). (9) "This verdict was wrong" button that records block id and time, to prioritise data review. (10) Ask for a sign photo only where confidence on the block is low and you are stopped.
**D. Prediction.** (11) On-device personal history: where and when you usually find a spot, feeding `spot_likelihood` and `destination_ranker`. (12) Search-time per block (minutes from nearing the destination to parking). (13) Dwell time per block from departures (opt-in) as a turnover signal.
**E. Safety and alerts.** (14) Geofenced alerts on the parked block (snow, suspension, closure, street cleaning tomorrow) instead of city-wide. (15) Hydrant and driveway proximity warning when parking by hand. (16) Auto side-of-street from track bearing against `axis_deg`, to cut wrong-side verdicts (feeds the flip chip). (17) Alarm lead time from walking distance back to the car.
**F. Places.** (18) Home and work as local-only places for "your usual block" and overnight suggestions with that block's cleaning days. (19) Photo map: vault photos shown by place, with bearing.
**G. Community (needs a hosted server, explicit opt-in).** (20) Micro-confirmations near you ("is this sign still there?") block id only, never while moving. (21) 311 report prefill from the geotag (address, block, photo) for hydrant, driveway and illegal-parking reports.
**H. Guardrails (apply to all).** On-device by default; sharing only per item with block id plus a fixed category, never raw coordinates, never images; accuracy gates as in 0.9.0 (150 m drop, 50 m street, 25 m block); no prompts while moving (`speed_feed`); geofences over continuous tracking for battery; auto-expiry of old geotags and a "what is stored" screen; EXIF stripped on export by default; background-location use needs a Play justification and Data Safety update before any of E.14 ships.
**Status 0.9.3:** items 1 (walk-back distance/direction/directions; the leave-a-place notification is NOT built), 2 (prompt after auto-park, in-app only), 4 (parking record) and 16 (auto side) are built; see CHANGELOG 0.9.3.
**Recommended order.** First 1, 2, 4, 16 (high value, fully on-device, no server). Then 5, 6, 8, 14. Then 11, 12, 18. Server-dependent items (13, 20, 21) only after the privacy decision in 25.1.

### 26.1 Walk-back, geotag and navigation expansion (2026-12-01, owner asked for more; ideas only, nothing here is built)
Positioning: the big map apps have proprietary live traffic and transit data we cannot match. CurbWatch's edge is the last 50 metres (where those apps are weakest: garages, lots, dense blocks), curb rules, offline use and privacy. Ranked by value for effort.

**Where the car really is (accuracy).** (1) *Last driving fix*: keep a short, on-device-only buffer of recent driving positions (about 5 minutes, never stored long or sent) and pin the car where speed dropped to zero, not where the phone is when you tap late (people often walk 50 to 100 m first). (2) *Bluetooth-disconnect pin*: the car's Bluetooth dropping is the best "I just left the car" signal; the service exists (`bluetooth_auto_pin_service`), cross-check with (1). (3) *Step dead-reckoning* for the last metres between tall buildings. (4) *Show accuracy honestly* ("about 8 m") and a Bronx field-test protocol with real GPS traces (Fordham Rd, Grand Concourse, Arthur Ave, Co-op City) so claims rest on measured error.
**Finding it on foot (no network).** (5) *In-app compass arrow* to the car using the phone's heading, with distance, haptic pulses that quicken as you get close, and voice ("car 40 metres ahead, slightly left") using the existing voice module and six languages. (6) *Offline pedestrian routing* for the Bronx from an OpenStreetMap sidewalk graph on the phone, so turn-by-turn works underground and sends nothing to anyone; the maps-app hand-off stays as the fallback. (7) *Apple Watch / Wear OS glance* with the arrow, so the phone can stay in a pocket.
**Garages and lots.** (8) Read "Level 3, Row C" from the spot photo with the OCR already in the app and fill the garage note automatically. (9) Floor from the barometer where the phone has one.
**"My car is gone".** (10) One-tap "Car missing?" when you arrive and it is not there: show the nearest NYPD tow pound details and what to bring (from city open data and official pages, checked at build time, never typed from memory), plus how to report it stolen. Uses the plate lookup already built.
**Accessibility.** (11) Screen-reader-first walk-back (TalkBack/VoiceOver announce direction and distance changes), large-print and high-contrast arrow, haptic-only mode. (12) Step-free routing using NYC pedestrian-ramp and MTA elevator data, with an "accessible parking" layer (disability-placard spaces, where the data exists). (13) Drive-mode and Android Auto/CarPlay "where did I park" templates.
**Safety and awareness.** (14) Night walk-back preferences (lit, busier streets) and warnings for sidewalk sheds and closures (DOB permits and closures are already in the pack). (15) Opt-in "share my walk back" with one trusted contact (needs an SMS/share-sheet design; no server). (16) Alarm lead time = walking time back plus a buffer ("leave by 7:45 to move by 8:00") (Masterfile 26.17).
**More layers for the map (data work, same pipeline).** Film shoots ("no parking, filming") and street-event permits from open data, snow-priority routes, congestion-pricing zone warnings, school zones and speed cameras, bus lanes and ACE corridors, loading zones, EV chargers, bike lanes and Citi Bike docks, accessible spaces. Each ships as a signed, versioned pack so layers can be added without an app update.
**Expanding the map.** Region packs by borough (Bronx first, then Manhattan, Brooklyn, Queens, Staten Island: same DOT regulation and street-centreline pipeline, borough-specific ASP calendars), then Westchester and Long Island municipalities and upstate cities as separate rule packs, since each has its own rules. The signed-manifest and freshness machinery already supports per-pack updates. A pack must pass the same accuracy checks the Bronx pack does before it is offered.
**Order.** (1)(2) then (5)(11) then (10) then (8) then (6) then the layer and borough packs. Anything needing background location (1, 2, 15) waits for the Play justification and Data Safety update.

### 26.2 Status after 0.10.0 (2026-12-01)
Built (foreground only): compass arrow (item 5), voice/haptics, screen-reader live region (11, partial: no step-free routing), honest accuracy wording (4, without the Bronx field-test protocol), car-missing flow (10, Bronx pound only, static dated text), garage level from the photo (8), leave-by text (16, text only). **Not built, and why:** last-driving-fix pin and Bluetooth-disconnect pin (1, 2) need background location, so they wait for the Play justification and Data Safety update; offline pedestrian routing (6) needs an OpenStreetMap sidewalk graph built and shipped as a pack, which is a data project; step-free routing (12), watch glance (7), barometer floor (9), share-my-walk-back (15), night-route preferences (14); extra layers and other boroughs need new data pipelines and per-region accuracy checks. The tow-pound text is static: re-check nyc.gov before each release (owner reminder). Heading note: the arrow uses course over ground, so it needs a few steps of walking; adding the phone compass sensor would remove that wait but needs a new dependency and a device test.

## 27. Transit, special zones and cross-app recommendations (2026-12-01; research only, nothing here is built)
Method: three specialists (MTA data, in-app audit, parking-and-transit rules) worked from live sources and the code. Facts below were read on the pages named; anything unconfirmed is in 27.6. Owner asked for a complete map of the MTA system under the Transit button, plus ideas for special zones and the rest of the app.

### 27.1 What the app has today (code audit)
- **Transit button** (`_toggleTransit`, `transitOnly`): only hides streets more than 800 m (straight line) from a stop, which hides about 19% of the Bronx (9,824 of 12,104 segments pass). It draws nothing. The 125 stops (116 subway rows from data.ny.gov 39hk-dx4f, 9 hand-typed Metro-North with approximate coordinates) are loaded into `c.transit` and never used. No bus data, no line letters, no entrances, no elevator data, no walking path. Subway rows repeat by line (161 St-Yankee Stadium twice). Stops outside the Bronx (Manhattan, Queens) are in the pack.
- **Zones button** (`_toggleZones`, `showAce`): three overlays only, two hand-drawn industrial-zone rectangles (Hunts Point, Port Morris) and a 450 m circle at Yankee Stadium. No labels, no tap, no legend, colours not from the colour-blind/high-contrast palette. The button, tooltip and Settings text promise a bus-camera layer that does not exist (the guide text is correct). Bus-camera (ACE) flags come from street-name matching for Bx12/19/36/41 (348 segments, info only, never checked against the current list). Not modelled: school zones, speed cameras, bus lanes, bus stops, congestion pricing, film shoots, snow routes, loading zones.
- Transit is used nowhere else in the engine (ranker, likelihood, arrival plan, inspector show no nearest stop).
- Industrial zone rectangles also drive the truck overnight exemption (`rule_evaluator.dart:320`): a wrong box silently changes a verdict.

### 27.2 Verified facts to build on (sources fetched 2026-12-01)
- **Static feeds** (mta.info/developers; zips on rrgtfsfeeds.s3.amazonaws.com): `gtfs_subway.zip` (a few updates a year), `gtfs_supplemented.zip` (hourly, next 7 days of changes), `gtfs_bx.zip` and other borough bus zips plus `gtfs_busco.zip` (about quarterly; only the current bundle is kept), `gtfsmnr.zip` Metro-North, `gtfslirr.zip`. Staten Island Railway is in the subway feed. File sizes were not published.
- **Open datasets** (data.ny.gov/d/ID): subway stations and complexes `5f5g-n3cz` (complex ID, GTFS stop ID, routes, ADA status; updated 2026-11-25), entrances and exits `i9wp-a4ja`, station amenities `6yjv-fk7g`, bus stops `2ucp-7wg5` (stop points per route and direction), bus route shapes `bzwk-3hb4`, bus ACE/ABLE implementation dates `ki2b-sg5y`, elevator and escalator availability history `rc78-7x78` (history, not live). NYC Open Data: bus lanes on local streets `ycrg-ses3` (keyed to LION SegmentID), parking regulation locations and signs `nfid-uabd` (about 1M signs, daily), permitted events `tvpp-9vvx`, film permits `tg4x-b46p`.
- **Real time:** subway/SIR feeds are at api-endpoint.mta.info (Bronx lines 1/2/3/4/5/6/7 in the base feed, B/D/F/M in `-bdfm`, A/C/E in `-ace`); a third-party package says keys are no longer required for MTA GTFS feeds (not confirmed on an MTA page). Bus Time needs an account and key (`gtfsrt.prod.obanyc.com`). Elevator/escalator outage feeds (`nyct%2Fnyct_ene.json`) and service-alert JSON returned HTTP 200 with no key when tested 2026-12-02 (observed behaviour, not a published promise); subway, ACE, Metro-North and LIRR GTFS-RT also answered keyless; bus real-time is documented as key-required, so do not build on it.
- **Terms** (mta.info/developers/terms-and-conditions): free; you may host the data on a non-MTA server; an app must not serve it from MTA's servers; do not modify or delete data (simplifying shapes may conflict: ask); do not imply accuracy, completeness or timeliness or MTA endorsement; say it came from MTA; disclose when real-time lag exceeds 1 minute; MTA may change or end access. MTA logos, bullets and the official map need a licence from its licensing programme: use plain-text route labels and our own colours.
- **Bus stops, lanes, ACE (DOT/MTA):** a bus stop is "No Standing" (drop-off allowed only if it does not interfere with a bus); where signs overlap the stricter applies. ACE covers 76 routes by bus cameras (bus lane, bus stop, double parking), enforced 24/7 unless signed, thresholds over 5 min in a bus lane and over 2.5 min at a stop or double parked, fines $50 / $100 / $150 / $200 / $250 within 12 months, each route has a 60-day warning period first. Bronx routes on the ACE page: Bx2, 3, 5, 6-SBS, 7, 9, 11, 12-SBS, 15, 17, 19, 20, 21, 22, 28, 35, 36, 38, 41-SBS; only Bx21 was still in warning. So the app's Bx12/19/36/41-only list is incomplete.
- **Hydrants and corners:** 15 ft from a hydrant on either side. A universal 20 ft corner ban is NOT NYC law today (bill Intro 511-2026 pending): show it as pending, not as a rule.
- **Placards (PPPD):** never relax bus stop, hydrant, No Stopping or No Standing Anytime rules.
- **Special zones:** Etihad Park (NYCFC) is in Queens (Willets Point, expected 2027), not the Bronx; NYCFC still plays at Yankee Stadium until then. The Yankees run no surrounding lots (City Parking garages). Hunts Point industrial zone has a truck-parking pilot on Ryawa Ave (metered, ParkNYC; announced 2025 for a year, current status unknown). Film vehicles may park within 5 blocks including in No Standing (not for loading); film shows in the events dataset only if it affects streets 5 or more days.
- **Park and ride in the Bronx:** the city's Bronx Metro-North study says its four new East Bronx stations have no station parking and most Bronx riders walk; Woodlawn has a small lot. This is a walk-to-station city: the useful feature is walking time and curb legality near stations, not lot availability.

### 27.3 Recommendations, ranked (value for effort)
**A. Fix what is misleading now (no new data; one build).**
1. Make Zones honest: rename the button text/tooltip/Settings string (no "ACE" until it exists), put the zone colours in the palette (colour-blind and high contrast), add a legend, a name label on each zone, and tap-a-zone for a sheet saying what it is and what it changes. Add screen-reader state ("zones on, 3 shown").
2. Make Transit show something: draw the stops already loaded (names on zoom), let the radius be 400/800/1200 m (default tighter than 800: today it filters out only 19%), show "Nearest: <stop> 4 min walk" in the inspector, Nearby list, ranker and arrival plan, and announce the count. De-duplicate station rows and replace the hand-typed Metro-North list with the Metro-North feed. Add a test for the filter.
3. Replace hand-drawn industrial-zone rectangles with official boundaries (source to be found; see 27.6), because they change a rule outcome.
**B. The full transit map (ETL work, signed packs; the owner's main ask).**
4. Subway: stations and complexes (`5f5g-n3cz`), entrances (`i9wp-a4ja`) and route shapes from the subway GTFS; walking time from the car to the nearest entrance, not a station centre; ADA flag; line drawn in our own colours with text labels (no MTA bullets). Reconcile complex vs stop vs GTFS IDs once, in the ETL.
5. Bronx and cross-borough buses: stops `2ucp-7wg5` or `gtfs_bx`, shapes `bzwk-3hb4`, route index; SBS and local distinguished; tap a stop for routes. Handle the quarterly bundle cutover.
6. Metro-North Bronx stations from `gtfsmnr`, LIRR only for Penn/Grand Central connections.
7. Size: estimate 1 to 3 MB gzipped for the Bronx (a guess; measure). Ship as a separate signed transit pack so it updates without an app release; monthly plus each bus quarter.
**C. Bus stops, bus lanes and ACE as parking rules (the biggest parking value).**
8. Real ACE layer: a per-route status table (warning or fining, start date) from `ki2b-sg5y`, bus lane geometry from `ycrg-ses3`, bus stops as points. Show "bus stop: no standing" and "bus lane: camera enforced, $50 first" findings. The legal length of a stop zone is not in any source we found, so show it as caution near a stop, not as an exact rule, until the sign data (`nfid-uabd`) is joined.
9. Placard mode (if added) must never relax bus stop, hydrant or No Stopping.
**D. Special zones with real places.**
10. Event layer from permitted events `tvpp-9vvx` and film permits `tg4x-b46p` as dated overlays ("film shoot today, no parking"), school zones from signs, Yankee Stadium garages and walk routes, Hunts Point truck pilot (only after confirming it still runs). Etihad Park later, as a Queens pack. Make the stadium logic work offline from a cached schedule (today it depends on a server that does not exist).
**E. Using transit in the parking decisions.**
11. "Park here, ride there": choose a station and rank curb spots by walk to its entrances and legality; arrival plan includes the nearest stop; service-change warning when a weekend change sends people to your street.
12. Live service alerts, elevator outages (needs an MTA account) and bus real time (needs a key and a small hosted proxy, which conflicts with the no-backend stance): do alerts first, label "may not be real time" when over a minute old, never imply accuracy.
**F. Accessibility and across the app.**
13. Screen-reader state for every map toggle, a text list alternative to colour-only fills, elevator status on the walk-to-station line, an accessible-parking layer.
14. Translate the map screen: snackbars and guide text are English-only; over half of strings fall back to English in the other languages; the translations are machine-made and need review.
15. Run it on a real phone (nothing has run on a device), then Android Auto; add staleness indicators for ticket-risk data (a snapshot to 2026-12-01).
16. Replace per-segment circle drawing with line layers and tap-on-line (needs `promoteId`; section 23.7), which also makes zones and transit lines cheap to draw.

### 27.4 Recommended order
(1)(2) in the next build (honest labels, stops drawn, nearest stop shown). Then (4)(5)(6) as one transit pack with the licensing check done first. Then (8) ACE and bus lanes. Then (10) events. Then (11)(12). (3), (13) to (16) run alongside.

### 27.5 Licensing and owner actions
Email opendata@mtahq.org to confirm that bundling simplified shapes and stops in an app is allowed (the terms say do not modify data) and what the data.ny.gov licence is; read the MTA Data Feed Agreement (api.mta.info) which we could not open; ask the MTA licensing programme before showing any MTA bullet or logo. Elevator feeds worked without an account on 2026-12-02; no account is needed unless that changes. Do not embed a Bus Time key in the app.

### 27.6 Not verified (do not build on these yet)
Exact bus-stop no-standing length in feet; bus-lane dataset hours fields; whether Hunts Point truck pilot still runs (answered 2026-12-02: DOT still lists it); Yankee Stadium game-day street and tow rules; hospital-zone sign meaning; file sizes and rate limits of MTA feeds; whether alert feeds need a key (answered 2026-12-02: no key observed); endpoints of the elevator feeds; whether any Bronx station other than Woodlawn has a parking lot; official industrial-zone boundary source; the exact Metro-North Bronx station list (check against `gtfsmnr`); Bronx express bus redesign status; whether ACE route list on the MTA page has changed since 2026-12-01.


## 28. Status after 0.11.0 (2026-12-01)
Built from 27.3: A (zones named with tap sheet and key; transit stops, nearest entrance, radius setting), B (standalone pack, 1.04 MB), C (bus lanes drawn; camera route status per route). Not built: D events/film/school-zone overlays and offline stadium schedule; E park-here-ride-there ranking and live alerts; F i18n of the whole map screen, official IBZ boundaries, line-layer taps, device test.
Open facts to verify: Bx21 camera status (pack says fining from date+60 d; MTA page showed warning); what `implementation_date` means; MTA terms for bundling simplified shapes (email opendata@mtahq.org); Metro-North ADA. Pack rebuild: `python3 backend/etl/build_transit_pack.py` (about 45 s live).

## 29. Map, satellite and Gaussian splatting concepts (2026-12-01; research only, nothing here is built)
Source: `research/MAP_SPLAT_CONCEPTS.md` (ranked list with effort, Fold 5 cost and verdict risk). Five team reports sit behind it: imagery sources, map-systems audit, satellite design, splat technology, NYC data.
**Do first (no decisions needed):** blank map when the style fails to load; Light-theme inactive buttons and key white on white; kerb, transit and zone layers painted over verdict dots; only the nearest 40 curbs within 300 m drawn with no "search this area" cue; attribution button probably hidden behind the park button and search panel (needs one screenshot); transit vertices re-sent on every session update.
**Satellite and Hybrid:** new Street / Satellite / Hybrid setting (default Street), one Map button and sheet. Dots need a white plus dark ring and kerbs a double casing, because verdict colours alone fail on 78 to 99 percent of imagery pixels. Source: USGS ImageryOnly (public domain, tiles stop at zoom 16) as default; NYS ITS 2024 (about 12 in, zoom 19) only after written permission (email nysgis@its.ny.gov). NYC's own tile service has moved behind an API portal and returns a placeholder image; do not use. Esri, Google, Bing, Planet, Maxar and EOX are barred by terms. Online only in v1; imagery off by default with a first-use disclosure; privacy policy update needed. The map plugin has no tile-error event, so an automatic source fallback has no trigger.
**Gaussian splatting:** statistical face is recommended (network kernel likelihood on kerb lines using the street-axis data already in the pack, uncertainty cues, enforcement and hotspot layers); these can only affect the likelihood layer, never a verdict. 3D face: extruded building footprints (about 10 MB for the Bronx) first; block-evidence capture is niche; hero-block splat packs are a showpiece (4 to 15 MB each, separate route, map paused, thermal governor); street preview, splats inside the map, on-device training and splats while driving are gimmicks or unsafe. Fold 5 budget (inference, no Adreno 740 measurement exists): about 0.5 M visible splats sustained natively.
**Open facts to verify:** NYS imagery terms; OpenFreeMap rules for runtime layers and offline downloads; Adreno 740 splat speed and battery; whether a trained splat is a share-alike adaptation of CC BY-SA street photos (lawyer); Mapillary and KartaView terms pages; the app has no LICENSE file yet. Capture rules: strip audio, blur people and plates.
Not built: all of the above. Owner decisions pending: imagery source and default, default-off toggle wording, redesign direction (Dusk, Daylight, Signal), which concepts to build first.

## 30. Standing rule: easy on the eyes, always (2026-12-01)
**Owner rule, no exceptions:** every screen, map, theme, animation and new feature must be easy on the eyes under all conditions, whatever the screen brightness and however strong the sun glare. All maps must also be HD, HDR-like, ultra sharp and realistic. Every future design review and build checks this before shipping.
**How the rule is enforced (prototype in `research/real_map_lab/`, not built in the app):** (1) ambient light drives the look: dark room warms and dims; indoor is neutral; overcast and direct sun raise contrast, thicken kerb lines, enlarge pins and switch to a light, glare-proof panel with darkened verdict text. In the app this would read the phone's ambient light sensor, with a manual override. (2) No pure white or pure black anywhere: whites are warm off-white, darks are deep navy. (3) No flashing or pulsing; the selected pin gets a static ring. Motion eases and stops. (4) Imagery is sharpened gently (capped, so no harsh halos), drawn at up to 3x pixel density, with a mild tone curve instead of hard clipping. (5) Verdict colours never carry meaning alone: pins have icons and answer chips, and text colours are re-tuned per theme for contrast.
**Honest limits:** true HDR output needs an HDR-capable display and canvas support; the prototype uses tone mapping and local contrast, not a real HDR signal. Sharpness is capped by the source: NYS 2024 photos are about 12 in per pixel (native at zoom 19); zooming past that cannot add detail. Canvas filters used for tone are missing in Safari, so iOS needs another path. Nothing here is device-tested, and no contrast or glare measurement has been done on a real screen in sunlight. Next steps: add the rule to the design review checklist, run contrast checks on both themes (WCAG AA minimum), test on the Fold 5 in sun, respect the system reduce-motion and bold-text settings.

## 31. Walking street view: realism playbook (2026-12-01; research and prototype only, nothing is built in the app)
Sources: `research/WALKING_MAP_PLAYBOOK.md` (ranked list of 15 steps, techniques in plain words, comfort rules, what not to do, what was and was not verified) and `research/street/TECHNIQUES.md` (graphics techniques report). Prototype: `research/real_map_lab/` (walk mode with procedural facades, real sun and shadows, real sign text, tap-to-walk, collision, mini-map).
**Recommendation order:** real sidewalk/curb/roadbed geometry; real sun, sky and soft shadows; facade grammar driven by PLUTO; legible sign meshes from data; census-driven trees with impostors; street furniture and curb ramps; thermal governor; tiled per-district packs (about 30 to 70 MB each, estimate); only then photo fusion and hero-block splats.
**Standing rules applied:** section 30 (easy on the eyes: no flashing, no forced head bob, no pure white, glare-proof panel). No faces or plates in any asset; signs always from data; procedural facades labelled illustrative.
**Data found (verified live):** planimetric sidewalk 52n9-sdep, curbs 5xvt-8cbk, roadbed i36f-5ih7; PLUTO 64uk-42ks; ramps ufzp-rrqu; 3D Building Model is a 2014 file (257 MB, not opened); no street-light, crosswalk or sidewalk-width datasets; no usable street-level photo source found (full list: `research/street/DATA_SOURCES.md`).
**Open facts:** 3D Building Model contents unchecked; NYS imagery terms; Mapillary share-alike terms; Adreno 740 speed and thermal behaviour; all pack sizes are estimates. Not built and not device-tested.

## 32. Data securing: every open dataset the vision needs (2026-12-01)

Full plan: `research/DATA_SECURING_PLAN.md`. Script: `tools/data/secure_data.py`; hashed manifest: `tools/data/MANIFEST.json` (data itself stays outside git).

- **Done and verified:** 17 Bronx datasets downloaded, row-counted and SHA-256 hashed, 788 MB: footprints, sidewalk, curbs, roadbed, plazas, PLUTO, building elevation, street trees (2015 and current), pedestrian ramps, hydrants, benches, LinkNYC, speed humps, bike routes, street centerline, parking signs. `--verify` re-checks every hash. Bike routes paged 6,350 rows against a `count(*)` of 6,341; flagged in the manifest, cause not investigated.
- **Tiers:** A secured now; B secure by permission (NYS ortho, Mapillary, OTI oblique, DOT street lights); C derive (sidewalk width, crosswalks, medians, stoops); D capture ourselves (one hero block).
- **Pipeline:** raw lake (immutable) to normalise to per-district packs to signed delivery, with a weekly CI re-count against the live sources.
- **Open items for the owner:** send the NYS ITS permission email (draft in the plan); get a Mapillary token and measure coverage; choose where the data copies live; read and archive the NYC Open Data terms.
- **Not verified:** licence texts for NYS ortho, 3D Model and planimetrics; Mapillary coverage; pack size estimates.

## 33. Security and data-protection plan (2026-12-01)

Full plan: `research/SECURITY_PLAN.md`. Source: three read-only expert reviews (backend and API, mobile, data protection and IP). Nothing below is fixed in the app yet.

- **Owner's rule:** protect user data; share only anonymous aggregate data points that can feed the open and public datasets.
- **Anonymous contribution pipeline:** on-device decision; daily-rotating reporter id; salted hash with a secret pepper; hour-rounded time; publish a block-face fact only when at least 5 different reporters agree; banded or noised counts; raw reports (14-day retention) never published; separate `public_aggregates` store; linkage test before every release.
- **Top findings:** signatures fail open without a pinned key; plaintext on-device database and native location queues; sandbox-made release keystore beside its password; crowd reports need no identity and `/flagged` bulk-exports; report trails linkable via unsalted hash and exact time; iOS wipe skips native data yet reports success; no screen-capture protection; Dart code not obfuscated; `/metrics` and `/docs` open by default.
- **Protecting what the app creates:** shipped data cannot be secret, so use LICENSE and NOTICE, terms of service, separate packs by provenance (CI check blocks ODbL or CC BY-SA rows in proprietary packs), canary records outside verdict fields, signed expiring downloads, and a private repo. One privacy and IP lawyer review is needed.
- **Privacy policy must change:** reports are pseudonymous, not anonymous; disclose platform logs; document deletion; fill placeholders.
- **Future 3D and offline packs:** signed per-file manifests, version floor, encrypted licensed packs, hardened WebView (asset loader, no file access, no JS bridge, strict CSP), imagery never affects verdicts.
- **Owner decisions:** approve aggregate-only publishing and k = 5; pick CC0 or CC BY for aggregates; approve starting fixes 1 to 6; lawyer timing.

## 34. Data with direction, freshness rule, and Pinpoint me (2026-12-01)

**Owner's requests:** (1) the datasets must serve the app's core functions, not sit as data without direction; (2) use only 2025 and 2026 data and let new data flow in on a schedule and on demand; (3) a pinpoint feature that snaps any map back to the user's exact position from any distance.

**Direction for each dataset (mockup: Layers tab, labelled Core, Support or Visual).**
- Core to the verdict and position: curbs and street centerline (snap to the right curb and side), hydrants (15 ft rule), pedestrian ramps (do not block), bike lanes (no stopping), parking signs (the rule engine).
- Support: roadbed, sidewalks (walk-back routes), plazas, buildings and lots, LinkNYC kiosks (position helper), trees.
- Visual only: benches, speed humps.
- Rule to verify before the app states it as fact: the 15 ft hydrant distance and curb-ramp blocking are NYC rules as commonly stated; confirm the exact wording against NYC DOT before shipping the warnings.

**Freshness rule (proposed, needs owner confirmation of the split).** Live and event feeds must be from 2025 or 2026. Base geometry keeps its latest release with the age shown, and is replaced the day a newer release exists. Measured on 2026-12-01 from upstream dates: current (2025+): footprints, PLUTO, tree points, hydrants, benches, LinkNYC, speed humps, bike routes, centerline, signs. Older: sidewalk, curbs, roadbed, plazas (2024-04), building elevation (2023-09), ramps (2021-10, replacement `e7gc-ub6z` found, 2026-12-01), 2015 tree survey (2017, superseded by current tree points).

**Refresh system.** `tools/data/secure_data.py` now has `--check` (compare upstream update dates with the manifest; exit 2 if anything changed) and `--refresh` (re-pull only changed sources). Planned: a scheduled job running `--check`, an in-app "Check for updates" and per-layer "Refresh this layer", live feeds checked each time the app opens, and signed packs verified before they replace old ones.

**Pinpoint me (built in code, not in a build, not device-tested).** See Changelog "Unreleased". Replaces a one-shot GPS read that silently fell back to an old cached position. Pending: translations, an accuracy ring on the map, the web preview map, a phone test outdoors and indoors.

**Waiting on research:** the parking/streets and aggregate-data researchers had not reported when this was written; their findings (ticket, 311, crashes, closures, suspensions, traffic) will be merged into the ranked 2025-2026 list.

## 35. Citywide navigation (2026-12-02; built locally, unreleased, not device-tested)
**What exists:** a driving navigation feature for all five boroughs that works offline: road graph (9.6 MB asset), router, spoken turn-by-turn, search by address, street or intersection, off-route reroute, a Drive screen, and an on-foot / on-wheels appearance switch. Conditions that change the route or its time: rush hour by borough and hour, weather, today's closures, snow-plow priority, and tolls (9 MTA crossings plus the Manhattan congestion toll, with Fastest / Balanced / Avoid tolls and an E-ZPass choice).
**Where the features sit:** see `research/NAV_TIER_LADDER.md` (quickest wins to hardest, with the honest limit of each; PDF alongside).
**Toll facts (read 2026-12-02):** car rates effective 2026-01-04: $7.46 E-ZPass / $12.03 by mail at RFK, Whitestone, Throgs Neck, Carey, Queens Midtown and Verrazzano; Henry Hudson $3.42 / $8.87; Cross Bay and Marine Parkway $2.80 / $6.02. Congestion toll $9.00 peak / $2.25 overnight with E-ZPass ($13.50 / $3.30 by mail), peak 5 am-9 pm weekdays and 9 am-9 pm weekends, once a day, rising to $12 in 2028 and $15 in 2031; tunnel credit $1.50 at Carey and Queens Midtown (peak, E-ZPass). FDR Drive and West Side Highway are excluded from the zone. Re-read the agency pages before every release.
**Recommendations (written proactively):** (1) toll directions: 8 of 9 facilities are marked `directionVerified: true`; the one still false is the first entry in `assets/nav/tolls.json` (the RFK Manhattan leg): confirm it with the agency, then flip it. The flag is documentation only: the router charges the toll when a trip enters any listed borough (RFK: Bronx, Manhattan, Queens), so the unverified Manhattan leg is charged, which may over-quote a toll if the Manhattan-bound direction is free; (2) measure graph load time on a real phone before deciding on per-borough packs; (3) treat the weather multipliers as placeholders until drive data replaces them; (4) Android Auto navigation needs a Play review, so start it only after a device-tested build exists.
**Walking and parking, citywide (2026-12-02):** walking graph `nyc_walk.cwg` (108,079 segments, six components; Staten Island is separate), pedestrian router (1.34 m/s, junction waits, step streets x1.5) and a Walk screen reached from the map in on-foot mode. Parking is per-borough SQLite packs from `backend/etl/ingest_and_parse.py --borough M|K|Q|R`, all built and verified 2026-12-02 (Manhattan 46 MB, Brooklyn 75 MB, Queens 62 MB, Staten Island 10 MB, about 195 MB together). The app now has a pack registry and follows the map position between installed packs (`pack_registry.dart`, `LocalCurbDb.followLocation`); only the Bronx pack ships inside the app, the others need a download host that is not chosen yet. Pack switching is untested on a device and has no database-level test. Camera finding: DOT publishes no individual speed-camera locations. Speed-limit sign and keep-screen-on are built.
**Recommendations (walking/parking):** (1) decide pack hosting (a download host the app may reach; GitHub Releases needs a hosts exception) before building the loader; (2) measure walk and drive graph load time on a real phone; (3) add stair and curb-cut data only if a free city file exists; (4) test the Walk screen outdoors before any release.
**Open owner decisions:** OSM share-alike licence, Apple CarPlay maps entitlement, Play navigation listing.

## Standing rule: no spend (2026-12-02)
The project spends no money on any service. Paid hosting, paid APIs and developer accounts (Play $25, Apple $99) are owner decisions. Donations are welcome; an optional "Support this project" link (no tracking) needs the owner's donation URL. Pack hosting, if approved, is free GitHub Releases only, with no paid fallback.

## Wiring audit round (2026-12-02)
Five read-only audits (nav, settings/privacy, native, build, parking) found 2 blockers each in native and parking. Fixed in the tree: nav race, stream error, retry, resume, battery tip, arrival rule, data wipe of nav prefs, privacy policy, Gson rules, installPack guard. Open: iOS pbxproj, car "queued" wording, permit hard-finding, parked-session restore, pack delivery for the other four boroughs, credits additions, LICENSE. Nothing has been device-tested.

## 36. New Yorker expert audit (2026-12-02; research only, nothing built)
Five expert reviewers (street driver, pedestrian/transit, navigation product, open data and civic tech, everyday New Yorker) produced one merged, ranked list: `research/NYC_EXPERT_IDEAS.md` (+PDF), with the five full reports in `research/ideas_reports/`.
- **Fix first (trust):** active permits show a hard "no stopping" on at least 8 in 10 segments (type is never stored; the ETL reads a column that does not exist); "Legal" appears when no rule fires even with unparsed signs; plate lookup queries banned `nc67-uf89` (owner decision); alerts silently unchecked without a backend; Start discards the previewed route; 70 mph search heuristic; blocking feed calls; voice cuts itself off; pure white remains in two places.
- **Do-not-use datasets (add):** `nc67-uf89`, `qmh3-uvgq`, `kj7g-u4gp` (EV charging sessions carry per-session driver ids), crash persons and vehicles tables.
- **Facts (verified live 2026-12-02):** no open dataset publishes speed or red-light camera locations; film permits, Open Streets and SweepNYC are stale by business date (gate layers on the latest business date, never the "updated" date); Bronx tow pound 2444 Exterior St, Mon-Fri 8a-8p, Sat 8a-3p, all pounds closed on the six major holidays; right turn on red is illegal citywide except signed Staten Island intersections.
- **Top picks:** permit-type fix, honest "Not sure" verdict, Start adopts the preview, alternate-side morning card, events overlay, station-area curb search, elevator outages and alerts, tow flow, flood-prone curbs, truck-route routing. Owner decisions: plate lookup, GitHub Releases pack host, backend yes/no (free tier only), OSM licence, Apple account, donation URL.
- **Status 2026-12-02:** fixed in the tree (unreleased): permit demoted to caution, "Legal" relabelled, Start adopts the preview. Open: Not-sure state, heuristic, plate lookup, feeds not blocking the preview, redraw throttle, voice queue/ducking, native review of translations.
- **Status update 2026-12-02 (later):** the "Not sure" state is built for the two signals the shipped pack can support (no sign data on the block; pack older than 45 days). Unreadable signs are now covered too (`sign_notices` table, seed revision 7; 65 Bronx blocks / 469 signs; 223 further blocks carry orientation notes that are stored but do not change the answer). Feeds no longer block the route preview (4 s budget, side by side). Unconfirmed curb side now shows "Not sure" until Flip (restored from the park record; wiring untested). Still open: and the "alerts not checked" chip.


## 37. Roadmap close-out (2026-12-02)
**Done and in the tree (unreleased, never run on a phone):** permit caution, "No restriction found" label, Start uses the preview, "Not sure" in four forms (no sign data, old pack, unreadable signs, coin-flip curb side), route preview feed budget, provable A* heuristic, voice ducking, restored-session re-arm, credits, iOS project lists the CarPlay file, toll-direction text corrected.
**Decided, no change:** the "alerts not checked" chip. The map and the curb sheet already show the live-alerts status banner (fresh / checking / never checked / stale). A suspended alternate-side day makes parking MORE permissive, so an unchecked alert feed can only make the app too strict, never too lax; marking "allowed" answers as "Not sure" for it would point the wrong way. Revisit if a feed can add restrictions.
**Still open, engineering:** voice prompt queue (a new prompt still cuts the old one); turn the unconfirmed-side wiring into an automated test; truck routing and DeadReckoning/FixRate wiring; Data Layers Lab update for the new states; native review of all machine translations; iOS needs a Mac build and Apple's CarPlay entitlement.
**Blocked on the owner (nothing here can be done by the build):** plate lookup (still queries the banned nc67-uf89 dataset: remove or replace with a redirect), pack hosting for the other four boroughs (free GitHub Releases proposed), backend yes/no (free tier only), OSM/ODbL, Apple developer account, donation URL, LICENSE choice, the ~11,000 NULL-county FY2026 ticket rows, k=5 and CC0-versus-CC BY confirmations, RFK Manhattan toll leg verification.


## 38. Six-team audit and master plan (2026-12-03)
Six read-only teams (code and dependencies, NY State roads, navigation UX, activity tracking, security and licences, backlog) wrote reports in `research/audit2/`; the merged, ranked plan is `research/audit2/MASTER_PLAN.md` (copied below in summary). **Built in wave 1:** no route redraw per GPS fix, single seed copy on first install, FastAPI/Starlette upgrade and a download-cap bypass fix, CAMERA permission removed. **Corrections to earlier text:** the Masterfile line saying release builds verify nothing without a key is wrong (release builds reject every manifest until an Ed25519 key is pinned); parsing `ET n` as a highway exit number is unsafe; the "alerts not checked" reasoning holds for alternate-side suspensions but not for snow and flood soft findings; the app has 447 translation keys, not 308; the Bronx seed turns "Not sure: old" on 2027-01-15 unless a newer pack is installed. **Owner decisions:** see the master plan list, plus the repo being public with no licence.

## 39. Target devices (standing requirement, 2026-12-03)
The app must function equally on the owner's two Android devices: **Galaxy Z Fold 5** (cover screen about 344 dp wide; unfolded about 690 dp, nearly square; folding while navigating must not restart or lose state) and **Galaxy Tab S9 FE** (about 800 x 1280 dp portrait, 1280 x 800 landscape).
- Rules: no orientation lock, no aspect-ratio cap, resizing stays on, configuration changes handled in place (guarded by `adaptive_layout_test`). Window classes follow Material 3 (under 600 compact, 600-839 medium, 840 and up expanded) in `core/ui/adaptive.dart`.
- Built: list and form screens (settings, vault, 311 tracker, what's new, find car, car missing) use `AdaptiveBody` (640 dp reading column); map HUD and discovery panel are capped cards on wide windows; overlay layout tested at both Fold sizes and both Tab orientations.
- Two-pane navigation built (left pane on windows 600 dp and wider, next-four-turns list on tall windows; rules unit-tested, screen not widget-tested).
- Not yet built: Fold tabletop/posture handling, S Pen and keyboard shortcuts, split-screen/multi-window testing on hardware. Nothing has run on either device.
- Android Auto is unaffected (separate car screens).

## 40. Beyond-the-box ideas (2026-12-03, research only, nothing built)
Full list with effort, blockers and rationale: `research/IDEAS_BEYOND_THE_BOX.md` (+PDF). Top ten, in order: arrive-and-park mode; zero-permission auto-park (Samsung Routines, NFC, shortcuts); network ledger plus offline basemap; verdict receipts; temporary no-parking sources (film, events, snow, flood); rules-engine property and mutation tests; park-until planner and 7-day strip; vault biometric lock with hardware key; Fold and Tab features (Flex mode, S Pen, DeX, Edge panel); open curb-data export.
Checked in code today: New York clock is used regardless of phone timezone; backup is off; secure-screen exists; no biometric lock; no network ledger; basemap tiles come from tiles.openfreemap.org (each pan reveals the viewed area). Written design principle added: never rank or route by crime or enforcement-demographic data.
Owner decisions this list waits on: OSM/ODbL (offline basemap), backend yes/no and manifest signing key (anonymous contributions, transparency log), pack/page hosting, open-spec licence check.

## 41. Council review of the ideas (2026-12-03, research only)
The Security Council (wireless, anti-phishing, red team, mobile security, detection) reviewed section 40. Merged findings, per-idea verdicts and the new order: `research/COUNCIL_REVIEW.md` (+PDF); full reports in `research/council/`. No mutation testing or device test was run (nothing built); one reported finding was re-checked directly.
Defects found in today's app, to fix first (Wave 0): lock-screen notifications are public and name the street; parked position sits in plain preferences and the widget; weather failure reads as "clear"; the aggregate-only privacy statement is not true of plate watch, address search and reservation links; live server endpoints lack a k floor and send a stable install id; 17.1% of signs are unparsed but only 469 are flagged "verify on sign"; 65.4% of blocks show construction-permit caution with no purpose text; a one-hour false-legal band on spring-forward night; secure-storage package on a deprecated path.
Verdict changes: verdict receipts redesigned (worst privacy downside); vault lock becomes an app-level gate; zero-permission auto-park shrunk to confirm-only shortcuts and tile; network ledger needs a declared entry for map tiles; anonymous contributions and local notes deferred; car-as-sensor dropped.

