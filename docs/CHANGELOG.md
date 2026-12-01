# Bronx CurbWatch: Changelog (canonical)

Amend in place; newest first. Each entry maps to a node in `curbwatch-architecture.svg` (tag in brackets).

## 0.6.0 · 2026-12-01 · Spot likelihood, motion parking detection, settings hub, privacy vault, hardening (English-only)
Format: Keep a Changelog (Added / Changed / Fixed / Security / Not verified). Nothing in this section has run on a device. "Tests" means unit and widget tests run by `flutter test` and `pytest` on a development machine. Team structure and process: Masterfile section 19.

**Test counts (release gate 2026-12-01):** `flutter analyze` no issues; `flutter test` 578 passed, 0 failed; backend `pytest` 70 passed; `tools/verify_all.sh --quick` all gates pass.

### Added
- [DEPLOY] Team E, backend: `/readyz` (DB writable + required packs, 503 otherwise; for load balancers, the app never calls it), `/metrics` (Prometheus text, aggregate counters, optional bearer token), hardened Docker image (pinned python 3.12.8-slim-bookworm, non-root uid 10001, entrypoint volume chown, healthcheck, no access log), `backend/fly.toml`, `backend/render.yaml` (both set `CURBWATCH_TRUST_PROXY=1`, hops 1), `backend/.dockerignore`, `backend/README.md`, `etl/verify_pack.py` (truncated-pack guard), `.github/workflows/etl-refresh.yml` (weekly pack rebuild, optional GitHub Release), `requirements-dev.txt`.
- [API] Team E: per-client rate limits (GET 120/min, pulse 6/min, reports 6/min, other writes), body cap 8192 bytes (413), 429 with `Retry-After`, strict CORS (localhost only unless `CURBWATCH_CORS_ORIGINS`), security headers, optional trusted-proxy client IP, one-time warning when `X-Forwarded-For` arrives while trust is off. `/healthz` and `/readyz` are exempt.
- [API] Team E: optional Ed25519 manifest signing (`api/manifest_signing.py`, `keygen`/`verify` CLI, `signature{alg,key_id,value}` in the manifest).
- [API] Teams C and E: fifth report kind `rule_wrong` ("Rule is wrong here", R17) and `GET /v1/reports/flagged` (segments with 3 or more distinct reporters in 14 days, limit 1 to 1000, parameterised SQL). It is a hint feed only: nothing in the app or ETL consumes it yet and it never changes a verdict.
- [DISCOVERY] Team A: R2 spot-likelihood estimate (0-100, Easy/Moderate/Hard, reasons; inspector card, toggleable ring map layer, Now/+30m/+1h/custom arrival chooser), R5 NYC GeoSearch destination search ranked by verdict, likelihood and approximate walk (x1.3, 80 m/min), R6 garage fallback with SpotHero/ParkWhiz https links (only those two hosts, https only). New: `spot_likelihood.dart`, `destination_ranker.dart`, `geosearch.dart`, `reservation_links.dart`, `arrival_plan.dart`, `discovery_controller.dart`, `likelihood_widgets.dart`, `garage_fallback_card.dart`, `discovery_panel.dart`.
- [AUTOMATION] Team B: R3 opt-in motion parking detection (Activity Recognition + Android Auto disconnect; debounce state machine; 60 s drive then 1/2/5 min stillness, default 2; AA disconnect confirms after 30 s; stale events over 30 min dropped; 60 m duplicate suppression; auto-clear offer after 45 s driving or car reconnect +90 s, once per session). R4 "Park here?" notification (channels `curb_prompt`, `curb_plate_watch`; actions Park here/Dismiss, End session/Keep parked; never starts a session without a tap). R10 opt-in 12-hourly plate watch via WorkManager (silent baseline first run, seen list capped at 500). Native: `ActivityTransitionReceiver.kt`, `ActivityBootReceiver`, channel `com.bronxcurbwatch/activity`, ACTIVITY_RECOGNITION permissions. Deps: `workmanager ^0.10.10` (Flutter floor now >=3.38.0), play-services-location 21.3.0.
- [TICKETS] Team C: R7 ParkNYC hand-off (`pay_for_parking.dart`): opens the official ParkNYC store page (Play `net.sharewire.Nycdot`, iOS id1135073877, IDs checked 2026-12-01) and copies the meter zone number only when it is 4-8 digits (demo ids never shown). No payment is handled and ParkMobile is deliberately not used. R8 311 hand-off (`report_311_sheet.dart`): opens the official NYC311 knowledge-article page for blocked hydrant, blocked driveway, illegal parking or abandoned vehicle (it does NOT open or prefill a form; the form is a dynamic flow with no stable deep link) and copies the location. Status lookup by request number from `erm2-nwe9` (`lookup311`, sends only the number to data.cityofnewyork.us, no retries) with a local tracker (`sr311.dart`, `sr311_store.dart`, `sr311_tracker_screen.dart`).
- [DATA FINDING] Team C: R9 dismissal odds were NOT BUILT. `nc67-uf89` is not a representative outcome sample: 77% of rows lack hearing status, and the 2016-18 not-guilty share computed from it was 45.9% against the DOF FY26 citywide figure of 24.18%. Showing odds from it would mislead, so `backend/etl/ticket_odds.py` was removed.
- [PRIVACY] Team D: `core/privacy/*`: vault photos encrypted at rest with AES-256-GCM (`photo_vault.dart`, key in Android Keystore / iOS Keychain through `flutter_secure_storage`, single-flight key provider, write-then-decrypt-verify-then-rename migration), `SecureImage`, "Export my data" (zip, secret-like keys excluded) and "Delete all my data" (`data_export.dart`, `data_wipe.dart`, `PrivacySection` in Settings), temp exports deleted after sharing (`temp_exports.dart`).
- [QUALITY] Team D: A2 session controller split into `closures_service`, `community_reports_service`, `pack_sync_service`, `paper_sign_rules` (public API unchanged); A3 catch blocks log through `CrashLog.recordError` or carry a `silent-ok:` reason (enforced by `no_silent_catch_test.dart`); A4 accessibility pass (48 dp targets, Semantics, text-safe verdict colours, "List nearby curbs" button as a screen-reader path to the inspector, 1.6x text overflow fixes); A5 shared bootstrap (`app_bootstrap.dart`, `app_bootstrap_native.dart`); A12 `VerdictHero` card with a Why line; A1 widget tests (discovery, hero, accessibility, privacy, bootstrap). Deps: `archive ^4.0.0` pinned. CI: `ios-build` job (never run).
- [HARDENING] Team G: app-side 429 handling (`curbwatch_api.dart`): shared response check, `Retry-After` parsing clamped to 1-600 s, `RateLimitedException`, per-endpoint blocked-until (no retry storms), departures dropped on 429 and never requeued, `postReport` distinguishes daily limit from per-IP slow-down, other 4xx never retried, pack download deletes partial files, 30 s stall timeout and 10 min total cap. GeoSearch 429 maps to "Slow down" with a 10 s local cooldown; a stale geosearch result is dropped after the await. Dart Ed25519 manifest verification (`manifest_signature.dart`, `package:cryptography`, key from `--dart-define=CURBWATCH_MANIFEST_PUBKEY` or `_PUBKEYS`, canonical JSON identical to the Python signer, verified before any pack field is read; tested against a cross-language fixture produced by the real signer). Serialised map redraw (`coalescing_runner.dart`), shared overlay layout (`map_overlay_layout.dart`), one vault snapshot per ranking pass (30 curbs = 1 vault read, `ranking_vault_reads_test.dart`), bounded parallel map (`bounded_map.dart`), speed feed for the parking detector (`speed_feed.dart`), R8 keep rules documented in `proguard-rules.pro`, server manifest hash cache keyed on path, mtime, size and inode (`test_manifest_cache.py`).
- [BUILD] Signing: release build fails closed. With neither `key.properties` nor the `CURBWATCH_KEYSTORE_*` environment variables, `assembleRelease`/bundle/package tasks abort; debug signing needs an explicit `-PallowDebugSigning=true` or `ALLOW_DEBUG_SIGNING=1` and appends `-debugsigned` to the version name. `tools/signing/verify_apk.sh` compares the APK certificate SHA-256 with the pinned `tools/signing/release-cert.sha256`. CI passes the four signing secrets through `env:` (never interpolated into script text), fails pushes and manual runs when `ANDROID_KEYSTORE_BASE64` is empty, and labels fork-PR artifacts `DEBUGSIGNED-NOT-FOR-RELEASE`. Key custody caveat: the keystore was generated in an automated sandbox and sits beside its password. Before any Play or side-load release the owner should generate their own key on a machine they control, use Play App Signing with a separate upload key, and update the pinned fingerprint. Existing installs of debug-signed builds will not update in place over a differently signed APK.
- [AUDIT] Team H: `tools/verify_all.sh` gates (analyze, Dart tests, pytest, secrets in tree and history, forbidden hosts with documented exceptions in `tools/audit/host_exceptions.txt`, English-only/localisation scan, plate and location privacy greps, exactly three canonical docs with current PDFs, no key/jks/build outputs tracked or staged, signing fails closed, version consistency, cross-team consistency). H countersigns recorded on the board for A, B, C, E and G; D's second round and S and L are pending H.
- [PRIVACY FIX] Team B, found by H: plate numbers could reach the shareable diagnostics log through an exception that embeds the request URL. `plate_watch.dart` now logs only the outcome and error type; `safe_error.dart` scrubs URLs, query strings and plate/state fragments from every `CrashLog` message and stack (`log_privacy_test.dart`).
- [TEAM X] Standing cross-functional audit-and-fix squad (one expert per team) added 2026-12-01. X-F (docs, ledger, git custody) wrote this section and Masterfile sections 14, 16, 17, 19 and the architecture diagram, and rewrote `tools/release_git.sh` to group every file by path.
- [FIX at release] HUD vehicle-profile TalkBack label spacing; `applyGlobalSettings` no longer needs a Flutter binding; detector re-checks a car still at the pin every 15 s instead of every second (X-B); empty-statement lint removed.
- [DOCS] Team F: Masterfile sections 12-18 (resume guide, build chronicle, roadmap ledger, runbook, limitations register, decision log, repository custody); `.gitattributes`; `tools/release_git.sh`.
- [SETTINGS] Team S settings hub (`core/settings/*`, `features/settings/*`, `test/settings/`): ships in 0.6.0; tests pass.
- [I18N] DEFERRED to 0.7.0: Team L scaffold and registry (`tools/i18n/`, `core/l10n/curb_locales.dart`) ship, but only English is bundled (`CurbLocales.shippedTags = {'en'}`). No translated text is shipped; the language picker is hidden.

### Changed
- [REPO] 2026-12-01: GitHub repo creation/push attempted by request but blocked (GH_TOKEN invalid per `gh auth status`); nothing pushed. The repository does not exist on GitHub yet. The owner must create `CosmicGrub/bronx-curbwatch`; see Masterfile section 18 and the commands printed by `tools/release_git.sh`.
- [CI] `build.yml`: backend job installs `requirements-dev.txt`; default `CURBWATCH_API` is empty (offline-first) instead of the emulator-only address; signing and pinned-certificate verification steps; `ios-build` job.
- [DEFAULTS] Plate-watch and prompt notifications use private lock-screen visibility so street and curb side are not shown on a locked phone (Team B).
- [DOCS] Team X-F: roadmap ledger recounted; limitations register reworked; R11-R16 recorded as numbers never used.

### Fixed
- Team B: stale last-known fix capped at 90 s and passed to Dart with age and accuracy; queued motion events (with coordinates) removed when motion detection is turned off and stale ones dropped on drain; duplicate cold-start notification taps de-duplicated and serialised; invalid plate state no longer retries forever and 429 no longer triggers a short retry.
- Team D, in Team A files: likelihood header overflow at 1.6x text.
- Team D: photo-key creation race that could make migrated photos undecryptable (found by H, fixed with single-flight key provider and regression tests).

### Security
- Rate limiting, body cap, CORS, security headers, signed manifests (server), and now app-side signature verification. **Verification is only effective when a public key is pinned at build time** (`--dart-define=CURBWATCH_MANIFEST_PUBKEY`). With the define empty the app verifies nothing, and no shipped APK so far has a key pinned.
- Privacy invariants re-checked by Team H: plates go only to data.cityofnewyork.us; location stays on device except the opt-in segment-level departure pulse; no free text; 311/ParkNYC/SpotHero/ParkWhiz open in the external browser only.

### Not verified
- Release build 0.6.0+6 (versionCode 2006 arm64) built and signed; `apksigner` verifies and the certificate matches the pinned SHA-256; ActivityTransitionReceiver and ActivityBootReceiver are in the merged manifest and the dex (R8 kept them). The "release without key aborts" Gradle run timed out in the sandbox and was not completed; only the static gate 9b covers it.
- Deferred to 0.7.0: Team L languages, Team K gap closers, Team X audits, Team R pipeline pre-flight, GitHub branch/tag protections.
- Nothing in 0.6.0 has run on a device (no emulator or phone). Not Gradle-built end to end: the signing abort path and the R8 keep rules for the new receivers and WorkManager worker (analysis only). Never run anywhere: `ios-build` job, `etl-refresh`, Fly/Render deploys, the CI emulator smoke test. Prompt notifications, motion detection, plate-watch timing and TalkBack are untested on hardware. Photo encryption, export and delete are unit-tested with fakes only; `DbPrivacySource` SQL has not run against real SQLite. SpotHero search parameters are unverified. Spot-likelihood weights are judgement calls. Statute citations, fines and DOF clocks remain unverified. See Masterfile section 16.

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
