# Bronx CurbWatch: Changelog (canonical)

Amend in place; newest first. Each entry maps to a node in `curbwatch-architecture.svg` (tag in brackets).

## 0.5.0 · 2026-12-01 · New datasets, closures, plate lookup, audit fixes
- [DATA] `etl/add_ticket_risk.py` adds per-street ticket statistics to the pack from NYC Open Data Parking Violations Issued (FY2027, `pvqr-7yc4`): 839 Bronx streets, 20,534 (code, hour) cells, 95.3% of tickets matched to pack streets. Aggregates only; speed/red-light camera codes excluded; cells under 3 dropped; future-dated rows filtered. Pack revision bumped so installs upgrade.
- [UI] Inspector shows "Higher/Typical/Lower ticket activity" with top violation types and busiest hours, labelled as where tickets are written, not a rule.
- [DATA] Street closures (`i6b5-j7bu`, Bronx = borough code `X`) fetched directly from NYC Open Data (no server needed), cached 6 h, matched to blocks by street name and distance, classified roadway vs sidewalk impact. Shown as an informational card; the rule engine is unchanged.
- [VAULT] Plate lookup (`nc67-uf89`): opt-in, direct to NYC Open Data, shows open tickets with amount due, one-tap import into the vault with 14/3/1-day reminders.
- [FIX] Vault photos now copied from the picker's cache into app storage (Android can purge cache files).
- [FIX] Default API URL no longer points at the emulator-only `10.0.2.2`; with no `--dart-define=CURBWATCH_API` the app skips network calls instantly.
- [AUDIT] Codebase audit and competitive research recorded in the Masterfile (sections 9 and 10) with a prioritised, buildable backlog.
- [TEST] 71 Dart + 22 backend tests pass; analyze clean. Signed release split APKs built (versionCode 2005 for arm64); new tables verified inside the APK.
- Not verified: on-device behaviour of closures, plate lookup and ticket-risk cards; real-world accuracy of closure-to-block matching beyond name+distance; crowd reports and server overrides still need a hosted backend.

## 0.4.0 · 2026-12-01 · Roadmap push: widget, alerts, voice, disputes, crowd reports
- [ETL] Sign parser rewritten around `parse_sign_rules` (multi-window, days-after layout, HMP, taxi stand, reserved/AVO, `(SUPERSEDES)` stripping). Bronx pack now 12,104 segments and 49,752 rules; 82.8% of usable signs parsed (was 77%). Remaining unparsed are mostly non-regulatory; ~131 real signs (truck prohibition, farmers market, NYS road test, EV charging, press plates) are still unclassified.
- [DATA] Official NYC DOT ASP calendar scraped (`etl/sync_asp_calendar.py`, 91 entries, 2026-2027) and bundled into the app, so ASP suspensions work offline. Weather/emergency suspensions are not in that table.
- [UI] Override banner (today/tomorrow ASP suspended, snow alert, flood warning); per-verdict confidence chip; Report chip with confirmed community reports shown per block.
- [WIDGET] Android home-screen widget (status + live countdown), refreshed whenever the session changes.
- [ALERTS] First-alert (30/60/120 min) and last-chance (5/10/15 min) lead times configurable in Settings. Dispute hearing reminders (evening before 7 PM, morning of 7 AM).
- [VOICE] Optional spoken verdict on parking (flutter_tts, en-US); Settings switch.
- [DIAG] Local-only crash log (`FlutterError.onError`, `PlatformDispatcher.onError`), capped at 200 KB, shareable from Settings. Nothing is uploaded automatically.
- [VAULT] Dispute status tracking per ticket: not started, filed, hearing scheduled (date), won, lost, paid, plus notes.
- [API] `POST|GET /v1/reports`: four fixed report kinds, one vote per install (hashed token), 3 distinct reporters before others see it, 20/day per reporter, 14-day expiry. No free text, so nothing to moderate except counts.
- [TEST] 64 Dart + 21 backend tests pass; analyze clean. Release split APKs built and signed; widget receiver and resources verified in the APK (v0.4.0, versionCode 2004 for arm64).
- Not verified: on-device run of any of this; widget layout on a real launcher; TTS engine availability; crowd reports need a hosted backend (none exists, so the Report chip shows "Could not send" until one is deployed).

## 0.3.0 · 2026-11-30 · Live Bronx data + countdown, settings, ticket reminders
- [ETL] Verified against live NYC Open Data. Fixed permits dataset ID (`t62e-8n3k` was wrong; now `tqtj-sjs8`, filtered to active window), garages filter (`business_category = 'Garage & Parking Lot'`, capacity parsed from `detail`), meters (block-face LineStrings, rate/limit parsed from text columns). Bronx pack: 12,104 curb segments, 45,877 parsed sign rules (77% of usable signs), 16,965 hydrants, 1,229 meter zones, 13,623 permits, 232 garages, 125 transit stops. 31 MB.
- [DATA] App now ships the live Bronx pack (rebuilt 2026-11-30); existing installs auto-upgrade via `bundledSeedRevision`.
- [UI] Live "Move in Xh Ym" countdown on the session card; ongoing notification with move-by time; Settings screen (data source/age, driving mode, alert permission check, test alert, language); demo-data banner when a synthetic pack is loaded.
- [ALERTS] Ticket reminders at 14/3/1 days before the 30-day penalty (planner + 2 tests).
- [CI] Emulator smoke test launches the release APK and fails on the startup error screen.
- Known data limits: 23% of usable signs not parsed into rules; LinkNYC dataset has no Wi-Fi BSSIDs (RF side-snapping falls back to GPS + 1-tap flip); ASP-suspension/snow feeds and crowd reports not built yet.

## 0.2.1 · 2026-11-30 · Startup crash fix + English-only lock
- [UI] Fixed boot failure `invalid_icon: ic_stat_parking`: R8 resource shrinking stripped the notification drawable (referenced by string name only). Added `res/raw/keep.xml`; verified the drawable is present in the release APK.
- [I18N] App locked to en-US (`locale`/`supportedLocales`, `resourceConfigurations ["en"]`). Other languages deferred until localisation work starts.
- Lesson: release builds must be launched on a device; compile + tests did not catch this. Still no on-device verification here.

## 0.2.0 · 2026-11-30 · First verified Android build
- [ANDROID] Gradle 9.5.0 / AGP 9.3.1 / Kotlin 2.4.20, compileSdk+targetSdk 36, minSdk 24. Kotlin sources (Car App Library, receivers, channels) now compile.
- [BUILD] Debug and release APKs built with a real Gradle wrapper; release is R8-minified, shrunk and signed (apksigner verified). Per-ABI splits: arm64-v8a 46 MB, armeabi-v7a 37 MB, x86_64 48 MB.
- [TEST] 56 Dart tests + 15 backend tests pass; flutter analyze clean.
- Not verified: on-device run (no emulator/device here), Android Auto head unit, CarPlay (Swift uncompiled, needs Apple entitlement), live Socrata ingest.
- Build note: sandbox Maven Central rate limit (429) worked around with a local Gradle mirror init script (sandbox only, not in repo).

## 0.1.1 · 2026-11-30 · Web preview + CI
- [UI] `lib/main_web.dart` browser preview (pure-Dart engine on synthetic seed JSON, time slider, curb list).
- [CI] `.github/workflows/build.yml`: backend tests, release APK, web build.
- Verified: web build compiles and renders controls (map basemap not verifiable in sandbox). Still no APK.

## 0.1.0 · 2026-11-30 · Initial full build
- [ETL] Socrata ingest, sign parser, pack schema v3, fixture mode, manifest.
- [API] FastAPI overrides, packs, delta, pulse; TTL cache; 15 tests.
- [ENGINE] Pure rule evaluator with mission semantics, grace, fit, hydrant, truck rules, permits, stadium lockout.
- [STORAGE] Local curb DB; HMAC hardware-locked vehicle profile.
- [LOCATION] GPS + LinkNYC RSSI/RTT fusion with ambiguity flag and 1-tap flip; Bluetooth auto-pin; meter drift guard.
- [OCR] Receipt, paper-sign and summons parsing; 7-point defect audit; $350 boot/tow shield (configurable defaults).
- [SESSION] Orchestrator: alarms, car UI sync, departure pulse, pack sync.
- [UI] Lock sheet, map HUD, inspector, ASP shuffle assistant, vault, dispute PDF/CSV.
- [ANDROID] Car App Library service, screens, receivers (uncompiled).
- [IOS] CarPlay scene delegate (uncompiled).
- [TESTS] 56 Flutter tests; `flutter analyze` clean.
- Known limits: see Masterfile section 6.
