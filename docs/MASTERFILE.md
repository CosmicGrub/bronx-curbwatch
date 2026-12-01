# Bronx CurbWatch: Masterfile (canonical)

Version 0.5.0 · 2026-12-01 · Amend in place. Companion files: `CHANGELOG.md`, `curbwatch-architecture.svg`.

## 1. Purpose
Offline-first Bronx curb-rule engine: given vehicle, mission and time, answer whether a curb is legal now and for the mission horizon, alert before restrictions start, and help with receipts, paper signs and summons defenses. Includes Android Auto and CarPlay parking surfaces.

## 2. Components
| Layer | Path | Notes |
|---|---|---|
| ETL | `backend/etl/ingest_and_parse.py` | Socrata ingest, MUTCD sign-text parser, SQLite pack schema v3, `--fixture` offline mode |
| API | `backend/api/main.py`, `pack_manifest_sync.py` | Overrides (holidays, ASP calendar, NWS, Yankees lockout), packs, delta, departure pulse, community reports |
| Engine | `mobile/lib/core/engine/rule_evaluator.dart` | Pure and deterministic. All rule logic lives here |
| Storage | `core/storage/*` | Local curb DB; hardware-locked profile (SQLite singleton + HMAC-SHA256, Keystore secret) |
| Location | `core/location/*` | GPS + LinkNYC RSSI/RTT side-of-street fusion, Bluetooth auto-pin, meter drift guard |
| OCR | `core/ocr/*` | On-device ML Kit, adaptive binarization, receipt/sign/summons parsers, 7-point audit, boot/tow shield |
| Session | `core/session/session_controller.dart` | Orchestrator |
| UI | `features/*` | Lock sheet, map, curb inspector, vault, dispute PDF/CSV export |
| Android native | `mobile/android/**` | Car App Library 1.7.0 (PARKING), Bluetooth ACL receiver, Wi-Fi RTT bridge, home-screen widget (`CurbWidgetProvider`) |
| Open Data client | `core/sync/nyc_open_data.dart` | Key-less Socrata client: street closures, plate lookup; `ClosureMatcher` |
| Voice / Diagnostics | `core/voice/*`, `core/diagnostics/*` | Optional TTS readout; local-only crash log |
| iOS native | `mobile/ios/Runner/CarPlay/*` | CPPointOfInterestTemplate, CPInformationTemplate |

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
`GET /healthz`, `GET /v1/status/overrides`, `GET /v1/packs/manifest`, `GET /v1/packs/download/{boro}`, `GET /v1/curbs/delta`, `POST|GET /v1/pulse/departures`, `POST|GET /v1/reports`.

## 6. Verification state (honest)
- Verified: backend 22 pytest pass; Flutter `analyze` clean; 71 Flutter tests pass; release APK builds, signs and contains widget, icon and DB; Kotlin (incl. widget) compiles; live Socrata ingestion and dataset IDs.
- Not verified: any on-device run; widget on a real launcher; TTS; Swift/CarPlay compilation and entitlement; statute citations and fine/clock defaults; CI emulator smoke test (never run); web-preview map render.
- Seed DB is the live Bronx pack (2026-11-30 data). No backend is hosted, so server-fed overrides and crowd reports are inactive; the app falls back to offline data.

## 7. Open items / backlog
1. Compile and run Android and iOS native; fix first-build errors.
2. Real ETL run against NYC Open Data; verify dataset IDs and sign grammar coverage.
3. Verify legal citations, fine amounts and DOF clocks; make configurable via server.
4. Widget/integration tests for screens; golden tests.
5. Other boroughs (pack filenames reserved: M, Q, K, R).
6. Apple CarPlay parking entitlement request.

## 8. Sync locations
Repo `docs/`, Google Drive folder "Bronx CurbWatch (Canonical)", memory area `bronx-curbwatch`. All three must match.

## 9. Audit findings (2026-11-30, evidence from the code)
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

### Buildable backlog from the research (R-items)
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

## Roadmap (status as of v0.5.0)
1. **Real data**: DONE (live ingest, 82.8% parse, ticket statistics, closures). Remaining: ~131 unclassified signs; per-block unparsed counts (A12).
2. **Countdown, widget, voice, lead times, driving mode**: DONE.
3. **Verdict hero card and "Why" line** (A12).
4. **Hosted backend, hardening, scheduled ETL** (A6, A9, A11): unlocks crowd reports and server overrides.
5. **Quality**: widget/integration tests, service split, accessibility, error surfacing (A1-A5).
6. **Privacy**: vault encryption, export/delete my data (A7).
7. **Prediction and discovery**: R2, R5, R6.
8. **Automation**: R3, R4, R10.
9. **Ticket ecosystem**: R8, R9, R7, R17.
10. **Platforms**: compile CarPlay, run emulator smoke test, borough expansion (A8, A10).
11. **Localisation**: English-only (en-US) until explicitly started.
