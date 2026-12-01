# Bronx CurbWatch: Masterfile (canonical)

Version 0.4.0 · 2026-12-01 · Amend in place. Companion files: `CHANGELOG.md`, `curbwatch-architecture.svg`.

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
- Verified: backend 21 pytest pass; Flutter `analyze` clean; 64 Flutter tests pass; release APK builds, signs and contains widget, icon and DB; Kotlin (incl. widget) compiles; live Socrata ingestion and dataset IDs.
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

## Roadmap (status as of v0.4.0)
1. **Real data**: DONE (live ingest, 82.8% parse). Remaining: ~131 unclassified real signs; per-block unparsed-sign counts in the pack schema.
2. **Move-by countdown**: DONE (in-app, ongoing notification, home-screen widget).
3. **"Why" line** on every verdict plus verdict hero card (icon + text, not colour alone).
4. **ASP suspension / snow alerts**: DONE for the official calendar (offline) and NWS snow/flood (needs hosted backend). Remaining: emergency/weather suspensions feed (needs NYC 311 API key or hosted backend).
5. **Ticket tracker**: DONE (14/3/1 reminders, dispute stages, hearing reminders).
6. **Crowd reports**: DONE in code (API + app). Needs a hosted backend to be live.
7. **Fallback garages** with price and distance on a NO verdict.
8. **Driving mode, Settings, voice readout, configurable lead times**: DONE.
9. **Polish**: permission-rationale onboarding, skeleton loaders, empty states, haptics, high-contrast mode.
10. **Reliability**: local crash log DONE; CI emulator launch test written, unrun until the repo is on GitHub. Remaining: hosted backend, GitHub repo (token cannot create repos).
11. **Localisation**: app is English-only (en-US) until explicitly started.
