# Bronx CurbWatch: Code + Dependency Audit (audit2)

Scope: repo at /home/claude/bronx-curbwatch (HEAD d6d3519, working tree clean apart from research/audit2/). Audit date 2026-12-02. Read-only.
Tags: **V** = VERIFIED (I read the code, ran a check, or read a build artifact / registry response). **I** = INFERRED (reasoned from code or docs, not executed or measured).

Checks I actually ran: `dart analyze lib` (clean, "No issues found"); `flutter test test/nav/routing_test.dart` only (14/14 passed; printed "graph decode 234 ms, geocoder index 177 ms" on this desktop VM); a regex scan of every `on X {` handler; an import-graph scan for unreferenced files; `dart pub outdated`, pub.dev API (versions, licences, advisories), OSV.dev (PyPI), PyPI JSON; `aapt2 dump permissions`, `zipalign -c -P 16`, `readelf -lW` on the shipped arm64 APK (/home/claude/BronxCurbWatch-0.11.0+15-arm64-2026-12-02b.apk); read of the R8 `configuration.txt` / `seeds.txt` in mobile/build. I did NOT run the full Flutter suite, backend pytest, Gradle, Kotlin tests or any device.

Process note (honest): while probing pip I accidentally ran `pip download nothing` in backend/, which dropped `nothing-0.0.3-py2.py3-none-any.whl` there. I deleted it immediately; `git status` shows only `research/audit2/` untracked.

---

## 1. Verdict

The codebase is unusually disciplined for its size (28.7k lines Dart in lib/, 1.4k Kotlin, `dart analyze` clean, fail-closed signing, signed manifests, 16 KB-aligned native libs verified, a CI-style gate script, 83 test files). There is no blocker I can prove. The serious problems are concentrated in four places. (1) The backend resolves **starlette 0.41.3** (forced by `fastapi==0.115.6`), which has 14 OSV advisories including a FileResponse Range-header DoS on the very endpoint that advertises Range (`/v1/packs/download`), and the daily download cap can be bypassed with a `Range: bytes=1-` header. (2) Navigation is battery-hostile: the nav screen rebuilds and re-sends the entire route GeoJSON to MapLibre on every GPS fix (up to several per second, even screen-off under the foreground service), the GPS config is fixed at `bestForNavigation` / 3 m while the adaptive `FixRate` helper is dead code, and A* routing/graph parsing run synchronously on the UI isolate. (3) Hot-path DB reads are wasteful: a 60 s timer (not lifecycle-gated) re-reads the whole vault table, the per-curb estimate path is N+1 with a duplicated permits query, and a fresh install copies the 33.6 MB seed DB twice. (4) The rule engine is **not pure**: it imports the localisation layer (global mutable `CurbL10n.t`, `dart:ui`) directly and via `models/`, and the purity gate in `tools/verify_all.sh` only looks at the engine's own imports, so the transitive coupling is invisible; a documented exception already exists. Test coverage is strong on pure logic but has no real-SQLite tests at all (no `sqflite_common_ffi`), so every SQL path, the pack installer swap and the first-launch seed logic are unexercised. Dart-side dependencies have no applicable advisories (the three advisories that exist are fixed in versions below the locked ones), but several are 3-5 majors behind, and `flutter_secure_storage` 9.2.4 still sits on the deprecated alpha `androidx.security:security-crypto`.

---

## 2. Findings

Severity scale: blocker = cannot ship; high = fix before next release; medium = fix soon; low = hygiene. Effort: S (<half day), M (1-3 days), L (>3 days).

### 2a. Backend and supply chain

| ID | Sev | file:line | What is wrong | Why it matters | Fix | Eff | Tag |
|---|---|---|---|---|---|---|---|
| D1 | high | backend/requirements.txt:2; backend/api/main.py:442-463 | `fastapi==0.115.6` requires `starlette<0.42,>=0.40`; installed starlette is 0.41.3 (pip list in this sandbox, and the Dockerfile resolves the same). OSV lists 14 advisories for it, notably GHSA-7f5h-v6xp-fcq8 (O(n^2) Range merging in `FileResponse`, fixed 0.49.1, CVSS A:H), GHSA-2c2j-9gv5-cj73 (multipart DoS, 0.47.2), GHSA-86qp-5c8j-p5mr (Host header validation, 1.0.1). | `/v1/packs/download/{boro}` is a public unauthenticated `FileResponse` that explicitly supports Range (main.py:10, :463). One crafted Range header can pin the single Fly worker (UVICORN_WORKERS=1, 512 MB shared-cpu). The fly.toml comment admits the Host header is trusted when PUBLIC_BASE_URL is unset. | Bump fastapi to a release whose starlette floor is >= 0.49.1 (latest 0.165.0 needs starlette >= 1.6.0, a major step: run test_security_controls/test_hardening). Meanwhile cap request header size / reject multi-range `Range` at the proxy or in hardening.py. | M | V (versions, advisories); exploitability on the deployed config I |
| D2 | medium | backend/api/main.py:449-451 | Daily per-IP download cap is skipped when the Range header starts with anything other than `bytes=0-`. | Any client can bypass the cap by sending `Range: bytes=1-`; only the 10/min rate limit then applies (about 340 MB/min/IP of a 34 MB pack). Bandwidth abuse on a 1-machine Fly deployment. | Count every request; allow resume by recording served bytes per (ip, day) and only waiving the count while cumulative bytes < pack size. Add a pytest that two `bytes=1-` requests hit 429. | S | V (code) |
| D3 | medium | backend/requirements.txt (all lines); .github/workflows/build.yml:39,54 | Only 7 top-level pins; no lock file, no hashes, no `pip-audit`, no Dependabot (SECURITY_PLAN.md item 16 is still open). `cryptography>=43,<51` floats; 43.0.0 has 11 OSV advisories (fixed up to 48.0.1) and `<51` excludes 51.0.0, released today. Transitive packages (h11, anyio, idna, certifi, python-dotenv) are unpinned and resolve at build time, so images are not reproducible. | A fresh resolver can legally pick a vulnerable floor; the digest-pinned base image gives a false sense of reproducibility. | `pip-compile --generate-hashes` (or uv lock) for requirements.txt, floor `cryptography>=48.0.1`, add `pip-audit -r` to CI and a `.github/dependabot.yml` (pub, pip, gradle, actions). | S | V |
| D4 | low | backend/Dockerfile:6 | Base image python:3.12.8-slim-bookworm (Dec 2024) pinned by digest "read 2026-12-02". | Pinning is right, but 3.12.8 is two years of security patches behind the 3.12 line. | Re-pin to current 3.12.x digest. | S | I (patch gap not enumerated) |
| D5 | low | backend/requirements.txt:3 | `uvicorn[standard]` pulls uvloop, httptools, websockets, watchfiles, PyYAML, python-dotenv (GHSA-mf9w-mj56-hr94, set_key symlink; not exercised). The API has no websockets and no .env loading. `pyproj` is only imported by etl/ingest_and_parse.py, yet ships in the API image. | Attack surface and image size for no runtime benefit. | Plain `uvicorn` (h11) unless uvloop speed is measured to matter; split `requirements-etl.txt` for pyproj. | S | V (imports), I (benefit) |
| D6 | low | /opencc_python_reimplemented-0.1.7-py2.py3-none-any.whl | 482 KB wheel tracked in git at repo root, referenced nowhere except a note in SECURITY_PLAN.md. | Unknown provenance binary in the repo. | `git rm` it. | S | V |
| D7 | low | backend/docker-compose.yml:36; Dockerfile CMD | Compose and the image default to 2 workers; hardening.py:22 and fly.toml say limits are per process (2x allowance) and the pulse DB is single-writer. | Compose users silently get double rate limits. | Default `UVICORN_WORKERS=1` in compose. | S | V |

### 2b. Architecture, layering, duplication, dead code

| ID | Sev | file:line | What is wrong | Why it matters | Fix | Eff | Tag |
|---|---|---|---|---|---|---|---|
| A1 | medium | mobile/lib/core/engine/rule_evaluator.dart:6 (64 `CurbL10n` refs); core/models/curb_models.dart:2 (16 refs); core/models/vehicle_profile.dart:2 (4 refs); tools/audit/engine_import_exceptions.txt | The engine imports `../l10n/curb_l10n.dart`, which imports `dart:ui` (`PlatformDispatcher`) and the Flutter-generated `app_localizations.dart`, and reads a **global mutable static** (`CurbL10n.t`). Two more files in `models/` (which the engine imports and the gate allows) do the same. The gate in tools/verify_all.sh (~line 274-290) checks only `engine/*.dart` imports, so fixing the one listed exception would still leave the engine coupled through `models/`. | Contract "engine stays pure" is already broken (documented as a pending lead decision). Engine output depends on hidden global state, so it is not safely callable from a background isolate or in parallel tests without `CurbL10n.use()` ordering. | Inject a `RuleText` interface (or pre-resolved `Citations` object) via `EvalInput`; have models expose enums/codes and map to labels in the UI layer; make the gate follow `../models` imports transitively and add a Dart test that walks the import graph. | L | V |
| A2 | medium | mobile/lib/features/{vault/receipt_vault_screen.dart, vault/sr311_tracker_screen.dart, map/bronx_map_screen.dart, map/curb_inspector_sheet.dart, map/find_car_screen.dart, settings/privacy_section.dart} | 24 direct `c.db.*` calls from screens (putVault x5, getSetting/setSetting, garagesNear, metersNear, streetRisk, meterForSegment, listVault ...). | UI is coupled to the storage schema; no seam to add caching, batching or tests. | Move vault CRUD, extras queries and settings flags behind SessionController/services. | M | V |
| A3 | medium | core/session/session_controller.dart (1225 lines), features/map/bronx_map_screen.dart (1808), features/settings/settings_registry.dart (1390) | God objects. SessionController owns profile, overrides, nearby, parking session, alarms, car bridge, voice, transit, closures, reports, pack sync, settings wiring. | Every `_notify()` rebuilds everything listening; hard to reason about ordering (see P6, P11). | Continue the A2 service extraction (closures/reports/packSync are already out); split map screen into layers/controllers. | L | V (sizes), I (impact) |
| A4 | medium | session_controller.dart:297-298, 361-364, 887-896; features/settings/privacy_section.dart:72-73 | Two settings stores plus a third: legacy raw rows (`alert_lead_min`, `alert_final_min`, `driving_mode`, `voice`, `plate_lookup_ok`) on the controller, typed `s1.*` AppSettings (which already has `meterWarnLeadMin`), and SharedPreferences (nav.*, api caps, serial). `privacy_section.dart` resets `c.alertLeadMin = 60` by writing the field directly. | Duplicate state with different persistence/wipe paths; easy to miss one in "Delete all my data". | Migrate the legacy keys into AppSettings with a one-time import; one store. | M | V |
| A5 | low | core/session/walking_only.dart, core/privacy/secure_image.dart, core/privacy/secure_screen.dart, core/l10n/framework_delegates.dart, core/settings/appearance.dart | Widget/Flutter UI code lives under `core/`. | Blurs the layer boundary the engine rule depends on. | Move UI widgets to `features/` or `ui/`. | S | V |
| X1 | low | core/nav/dead_reckoning.dart (39 lines), core/nav/fix_rate.dart (15 lines) | Never imported by production code (import-graph scan; tests only). `FixRate` is documented as "saves battery" but nav uses a fixed filter (see P2). | Dead code that reads as a shipped feature. | Wire FixRate (P2) or delete both. | S | V |
| X2 | low | core/storage/local_curb_db.dart:263 (`applyDelta`, `_deltaKeys`), core/sync/curbwatch_api.dart:289 (`fetchDelta`) | No callers in lib/. Server `/v1/curbs/delta` says delta sync is NOT supported (main.py:466-484). | Untested, unreachable code that writes to the seed DB. | Delete both and the tombstones table in the pack schema. | S | V |
| X3 | low | core/ocr/receipt_ocr_service.dart:135 | `void unawaited(Future<void> f) {}` redefines dart:async's function. | Shadowing; breaks the day someone imports dart:async in that file. | Delete, import dart:async. | S | V |
| X4 | low | lib/main_web.dart (345 lines), assets/web/seed.json | Second app entrypoint with its own recompute path; no test references it. | Parallel logic that can drift from the engine. | Keep only if the web preview is a shipped deliverable; otherwise remove. | S | V (untested), I (drift) |
| Q1 | low | core/location/geo_utils.dart:3,10; core/nav/nav_geo.dart:4,9; core/nav/dead_reckoning.dart:33; core/sync/nyc_open_data.dart:319; features/map/experience/accuracy_ring.dart:12; curb_line_geometry.dart:22; core/transit/transit_pack.dart:59-60 | Five distance implementations with two earth radii (6371008.8 vs 6371000) plus hard-coded 111320 and `cos(40.85deg)=0.757`. | Inconsistent results at the cm level and a Bronx-latitude constant that is silently wrong elsewhere in NYC (error under 1%). | One `geo` module; derive cos(lat) from the query latitude. | S | V |
| Q2 | low | session_controller.dart `_exclusive`; core/privacy/photo_vault.dart:57; core/session/community_reports_service.dart:50; core/sync/freshness_guard.dart:66; core/diagnostics/crash_log.dart `_queue` | Single-flight/serial-queue pattern hand-written 5 times (a `CoalescingRunner` exists). | Each copy has its own error-swallowing variant (see E3). | Extract one `SerialQueue` utility in core/util with built-in logging. | S | V |
| Q3 | low | android/.../BluetoothAclReceiver.kt, ActivityTransitionReceiver.kt, auto/AutomotiveState.kt | enqueue/drain/wipe + age cutoff copy-pasted in three Kotlin files. | Same unguarded JSON parsing bug in all three (E5). | One `PersistedEventQueue` class. | S | V |
| Q4 | low | core/storage/local_curb_db.dart (rulesForSegments, unreadableSignsForSegments, permitsForSegments) | The 400-id `IN (...)` chunk loop and bbox query are repeated three times. | Easy to fix one and miss two. | Private `_inChunks` helper. | S | V |

### 2c. Error handling

| ID | Sev | file:line | What is wrong | Why it matters | Fix | Eff | Tag |
|---|---|---|---|---|---|---|---|
| E1 | medium | test/no_silent_catch_test.dart (regex needs `catch (`); 38 of 56 `on X {` handlers lack `silent-ok`/CrashLog, e.g. core/location/positioning_fusion_engine.dart:54,56,75,77; bluetooth_auto_pin_service.dart:67-107; activity_recognition_service.dart:51-97; automotive/automotive_bridge.dart:146-207; settings/storage_usage.dart:31-55; sync/geosearch.dart:81-98; settings/settings_controller.dart:117 | The A3 guard cannot see `on PlatformException {...}` handlers, `onError:` callbacks or `.catchError(...)`. The repo rule "every catch needs CrashLog or silent-ok" is therefore only enforced for 186 of ~240 handlers. (Script: scanned all `} on X {` bodies in lib/.) | Wi-Fi scan/RTT failure and Activity/Bluetooth channel failures return empty results with no trace, hiding permission loss in the field. | Extend the test regex to `\bon\s+\w+(\s+catch\s*\([^)]*\))?\s*\{`, `onError:` and `catchError(`; then add logging or markers. | S | V |
| E2 | medium | core/location/meter_drift_guard.dart:40 (`onError: (_) {}`), :31-38 | Stream error swallowed with no log; the listener also `await`s `notifier.showNow` with no try/catch. If location is revoked or GPS is off the guard silently stops while the UI shows it armed. The stream uses plain `LocationSettings` with no foreground-service config, so on Android 10+ without background location it likely stops delivering when the app is not visible. | A paid-meter "you left your zone" alert is a ticket-avoidance feature; silent failure is worst-case. | Log in `onError`, expose `isArmed`=false on error and tell the user; document or enforce foreground-only behaviour. | S | V (swallow), I (background behaviour) |
| E3 | low | core/location/pinpoint_engine.dart:212; core/privacy/photo_vault.dart:57; core/session/community_reports_service.dart:50; android MainActivity.kt (`runCatching{...}.getOrDefault(false)`, `catch (e: Exception) { result.success(false) }`), WifiRttBridge.kt (`runCatching { wifi.startScan() }`), ActivityTransitionReceiver.kt `runCatching` | Swallowed without a log or marker (Kotlin has no CrashLog equivalent at all). | Failures in the wipe path report only "false". | Add a Kotlin `Log.w` helper and use it; add markers in Dart. | S | V |
| E4 | low | core/app_bootstrap.dart:154-160 | BootFailureScreen prints raw `$error` (may contain paths or SQL text), has a hard-coded English title and no retry button. | Boot failure is a dead end; text is not scrubbed by `safeErrorText`. | Use `errorKind`, localised copy, a Retry that re-runs `bootSessionController`. | S | V |
| E5 | low | android .../BluetoothAclReceiver.kt `drain`, ActivityTransitionReceiver.kt `drain`, AutomotiveState.kt `drainPending` | The queue key is removed before elements are parsed with unguarded `arr.getJSONObject(i)`; one corrupt element throws inside the channel handler and loses the whole queue. | Lost "I just parked" events. | Parse inside `runCatching` per element; remove the key after success. | S | V |
| E6 | low | BluetoothAclReceiver.kt / ActivityTransitionReceiver.kt `enqueue` (`apply()`), no `goAsync()` | Receivers persist with async `apply()`; process can die right after `onReceive`. | Rare lost events. | `commit()` in receivers (tiny writes). | S | I |

### 2d. Performance, memory, battery

| ID | Sev | file:line | What is wrong | Why it matters | Fix | Eff | Tag |
|---|---|---|---|---|---|---|---|
| P1 | high | features/nav/nav_screen.dart:121-128 (`_onChange`), :131-174 (`_drawRoute`), :176-182 | `_onChange` runs on every NavController notification, i.e. every GPS fix (`NavController._onFix` notifies unconditionally). Each call rebuilds the full route as a GeoJSON Map (every `plan.geometry` point) and sends **two** `setGeoJsonSource` calls through the platform channel, plus a `moveCamera`. Fixes arrive every 3 m at `bestForNavigation`, so several per second at city speeds. The code still runs with the screen off under the foreground service. | The single largest CPU/GPU/battery cost in navigation: O(route points) JSON encode + MapLibre re-parse and re-tessellate per fix. | Cache the last drawn plan (identity + phase) and only call `_drawRoute` when it changes (preview, start, reroute); throttle camera updates (~500 ms) and skip them when the app is not resumed. | S | V (code); magnitude I |
| P2 | high | core/nav/foreground_location.dart:28-33; features/nav/nav_screen.dart:49; core/nav/fix_rate.dart | Guidance GPS is fixed at `bestForNavigation` with `distanceFilter: 3` for the whole trip. `FixRate.forState` (10 m stopped / 2 m near turn / 8 m highway) is never called. | Highest-power GPS mode continuously, including red lights and highway cruising. | Re-subscribe the position stream when the FixRate bucket changes (hysteresis), use `LocationAccuracy.high`, and on Android set `intervalDuration` (~1 s). Add a unit test. | M | V (config + dead code); battery gain I |
| P3 | medium | core/nav/router.dart:108-160 (`route`), :86-93 (`_edgeTime`), :95-103 (`_turnCost`); core/nav/nav_session.dart:209-225; features/nav/nav_controller.dart (`choose`) | A* runs synchronously on the UI isolate for preview and for every reroute. Each call allocates `Float64List/Int32List/Uint8List` of edge count (161,728 drive / 216,158 walk edges), and the hot loop allocates `RoadSeg` view objects (`graph.segs[s]`) per edge relaxation and per turn cost. `state = rerouting` + `notifyListeners()` is set immediately before the blocking call (nav_session.dart:216-222), so the "Rerouting" notice cannot paint before the block. | Long cross-borough routes and off-route events can drop frames while driving; phone cost not measured. | Read `_segLen/_segMph` arrays directly (no objects), reuse scratch buffers with a generation stamp, run preview/reroute in `Isolate.run` (graph arrays are transferable) and show the notice first. Add a time-budget test on a Bronx-to-Staten-Island route. | M | V (code); runtime I |
| P4 | medium | core/nav/road_graph.dart:123-206 (`fromBytes`), :209-226 (`_finish`), :261-280 (grid); features/nav/nav_controller.dart:146-170 | The 9.7 MB (drive) and 10.6 MB (walk) CWG files are parsed with per-element `ByteData` loops on the UI isolate, then `_finish` builds 67,581 + 107,675 growable `List<int>` objects (drive), the Geocoder builds name maps, and `warmUp` builds the spatial grid. Measured here (desktop VM): decode 234 ms + geocoder index 177 ms; grid documented at about 0.5 s. | About 0.9 s of main-isolate block on a desktop; a mid-range phone is slower. The nav spinner itself freezes. | `Isolate.run` the parse + index and return typed arrays; use `asTypedList` views instead of copy loops; build CSR adjacency (offset + data Int32List). | M | V (measured on desktop) |
| P5 | medium | features/nav/nav_controller.dart:140-170 (`_loading`, `_loadingWalk` static futures) | Both graphs stay resident for the process lifetime. Rough heap per graph: boxed adjacency lists (about 175k Lists), Geocoder `Map<int,Set<String>>` of 67k Sets, grid `Map<int,List<int>>` for 323k vertices, plus typed arrays. | Likely 80-100 MB each (my estimate) on a phone that also holds MapLibre + ML Kit; OOM risk on 3 GB devices. | CSR/sorted-key structures; drop the walking graph when leaving the walking screen; measure with DevTools. | M | I (not measured) |
| P6 | medium | core/session/session_controller.dart:401-408 (timer), :586-597 (`refreshNearby`), :537 (`buildTempRules`); core/storage/local_curb_db.dart:473-477 (`listVault`) | A 60 s `Timer.periodic` calls `refreshNearby(notify: true)` and is never paused on backgrounding (the code itself notes elsewhere that "Dart timers keep firing" in the background, bronx_map_screen.dart:1470). Every call runs `listVault(kinds:{paperSign})`, which does `SELECT *` over the **entire** vault (raw_text + data_json of every receipt/ticket) and filters in Dart, then `followLocation`, `segmentsNear` (decodes every row in the bbox), three batch queries, and `notify` which setStates the map screen. Also called on every map move > 120 m. | Pointless wakeups and full-table reads every minute, during navigation with the screen off too. Cost grows with the vault. | `WHERE kind IN (...)` (index `idx_vault_kind` exists); cache paper-sign rules until a vault write; skip the tick unless resumed and the view center or inputs changed. | S | V (code); impact I |
| P7 | medium | core/session/discovery_controller.dart:58-59; session_controller.dart:545-562 (`evaluateSegment`) | Per-curb estimates are N+1: `evaluateSegment` issues rulesFor + meterForSegment + unreadableSigns + permitsFor (+ hydrant), then `estimate` calls `permitsFor` **again** for the same segment. Batch methods (`rulesForSegments`, `permitsForSegments`) exist and are used by `refreshNearby` but not here. | About 5-6 platform-channel round trips per curb x up to 40+ curbs for each destination ranking / likelihood layer refresh. | Add a batch estimator that loads rules/permits/meters/risk for the id set once. | M | V |
| P8 | medium | core/storage/local_curb_db.dart:72-76, 101-107 | On a fresh install `needCopy` is true so the 33,583,104-byte seed asset is loaded (`rootBundle.load`) and written; then, because the brand-new user DB has no `seed_rev` row, line 101 treats the seed as stale, closes it, loads the asset again and rewrites it. | Two 33.6 MB reads into the Dart heap and two flushed writes on the first-launch boot path; no test covers `open()` (T1). | Write `seed_rev` immediately after the first copy (or skip the second block when `needCopy` ran). | S | V |
| P9 | medium | core/app_bootstrap_native.dart:23-52; session_controller.dart:348-409 (`init`) | Boot is a chain of about 20 sequential awaits (db open, alarms.init, TransitPack.open, settings load, profile x3, overlays, transit stops, 8 getSetting reads, session, bridge.drainPending, bluetooth.start, automation.init, `refreshNearby`) before `BootGate` shows the map. | Cold-start time to first interactive map is the sum, not the max; no timing exists. | `Future.wait` the independent reads; defer bluetooth/automation/refreshNearby to after the first frame. Add a startup stopwatch to CrashLog diagnostics. | M | V (code); timing unverified |
| P10 | low | features/map/bronx_map_screen.dart:325-470 (`_redrawNow`), :390-448 | Verdict dots/zones are annotation objects (`addCircles`/`removeCircles`), re-created on any signature change; kerb, transit and nav layers already use GeoJSON sources. Signature gating prevents blinking. `_extras.load` (DB reads when layers are on) runs before the signature check. | Annotation count scales with `maxDots`; two rendering systems to maintain. | One GeoJSON source with a data-driven circle layer and `queryRenderedFeatures` for taps; compute the signature before DB reads. | M | V |
| P11 | low | features/map/bronx_map_screen.dart:298-307 (`_onChanged`) | Every controller notify (including the 60 s tick with unchanged data) calls `setState` on the 1808-line screen, `_redraw`, `_updateTransit`, `_disc.refreshLayer`. | Needless rebuild work. | Slice listenables (ValueNotifier per concern) or diff before notifying. | M | V |
| P12 | low | core/app_bootstrap.dart:101-107, :87-93 | `build()` has side effects (`CurbColors.palette =`, `applyGlobalSettings`, `_scheduleSun`) and a palette change marks **every Element** dirty (`_rebuildAll`). | Works, but fragile and heavy; side effects in build can run more than once per frame. | Move to an InheritedNotifier/ThemeExtension; keep `_rebuildAll` only as fallback. | M | V |
| P13 | low | core/privacy/photo_vault.dart:125,155-181,244 | AES-GCM via pure-Dart `cryptography` (no `cryptography_flutter`) on the main isolate; saving does an encrypt + decrypt self-check round trip. | Jank for multi-MB photos and grids of thumbnails. | `compute()` / add `cryptography_flutter`; time a 2 MB photo. | S | I (not timed) |
| P14 | low | core/storage/local_curb_db.dart:113-130 (`switchPack`), :153-190 (`importPack`), :196-230 (`installPack`), :134-153 (`followLocation`) | The live `_seed` Database is closed and replaced while concurrent readers (the 60 s tick, map moves) may be mid-query; `followLocation` also opens/closes probe DBs on every refresh when 2+ packs are installed. | Possible `database_closed` errors during pack swaps; no real-SQLite test (T1). | Gate reads behind a read/write lock or hold a ref-counted handle during swap. | M | I |
| P15 | low | core/ocr/receipt_ocr_service.dart:109-127 | The binarised ticket image is written as a plaintext PNG into the cache directory and deleted fire-and-forget. | A ticket photo copy sits unencrypted in cache until the delete lands; crash in between leaves it. | Pass bytes to ML Kit via `InputImage.fromBytes`, or delete in `finally` and sweep at start. | S | V |

### 2e. Android manifest, ProGuard, native

| ID | Sev | file:line | What is wrong | Why it matters | Fix | Eff | Tag |
|---|---|---|---|---|---|---|---|
| AM1 | medium | android/app/src/main/AndroidManifest.xml (`CAMERA`); pub cache image_picker_android-0.8.13+25 ImagePickerDelegate.java:385, ImagePickerUtils.needRequestCameraPermission | `CAMERA` is declared, but capture goes through image_picker's system camera intent (`pickImage(source: ImageSource.camera)` in map/bronx_map_screen.dart:227 and vault/receipt_vault_screen.dart:71), which needs no permission. The plugin requests CAMERA at runtime **only because it finds it declared in the manifest**. | Adds a permission prompt and a failure mode (denied = capture blocked) for no benefit; extra Play data-safety surface. | Remove the permission (keep `uses-feature camera required=false`). | S | V (plugin source read; denial-blocks behaviour I) |
| AM2 | medium | AndroidManifest.xml (`NEARBY_WIFI_DEVICES` + `neverForLocation`); android/.../WifiRttBridge.kt:23,37-40,57 | Declared with `neverForLocation` but never requested or checked (the bridge checks only `ACCESS_FINE_LOCATION`), and Wi-Fi scans/RTT are used to derive position (`PositioningFusionEngine`, anchors table) which is exactly what the flag disclaims. | Permission is dead weight; the flag is a misstatement that Play review or the system can hold against you. | Remove it (FINE_LOCATION already gates the bridge), or drop `neverForLocation` and request it on API 33+. | S | V (code); policy consequence I |
| AM3 | low | WifiRttBridge.kt:39 (`wifi.scanResults` outside `runCatching`) | `scanResults` can throw `SecurityException` when location services are off; only `startScan` is guarded. | Channel error instead of an empty list (Dart catches `PlatformException` silently, E1). | Wrap in `runCatching`, return empty list. | S | I |
| AM4 | low | auto/CurbWatchCarAppService.kt:22-25 | Release builds use the library's `hosts_allowlist_sample` array as the production host allowlist. | The "sample" list is owned and changed by the library, not by you. | Copy the array into res/values and review each signature. | S | I |
| AM5 | low | auto/AutomotiveState.kt (K_USER, K_SESSION, K_CURBS), CarStopNotifier | Parked-car lat/lng, session and last map position live in plain SharedPreferences while the Dart user DB is SQLCipher-encrypted; excluded from backup (data_extraction_rules.xml, V). | Asymmetric at-rest protection of the same sensitive datum (rooted/forensic access). | Store only what the car UI needs, or use Jetpack `EncryptedFile` (watch the deprecation, see M-D1). | M | V |
| PG1 | medium | android/app/proguard-rules.pro:2 | `-keep class androidx.car.app.** { *; }` is redundant with the library's own consumer rules (`configuration.txt` lines 163-169) and keeps 4,889 of the 12,270 entries in the last `seeds.txt` (40%). | Defeats shrinking of the Car App Library; bigger dex. | Delete the rule, rebuild, run CarScreensTest and the Desktop Head Unit. | S | V (counts; the mapping dir is from a 04:37 build, the APK is 19:11); safety of deletion I |
| PG2 | low | proguard-rules.pro:3 | `-keep class com.bronxcurbwatch.auto.** { *; }` is broader than needed (manifest-referenced classes are kept automatically; only reflective ones need pins). | Minor. | Narrow to the CarAppService/Screen classes. | S | V |
| PG3 | info | proguard-rules.pro:5-56 | Rest of the file is sound: ML Kit non-Latin `-dontwarn`, explicit WorkManager `BackgroundWorker` pin, Gson model keep for flutter_local_notifications. SQLCipher JNI classes are covered by the library's consumer rules (configuration.txt:1047-1067, V). | None. | None. | - | V |
| AM-OK | info | Built APK | 16 KB page alignment verified: `zipalign -c -P 16` passes and every .so has LOAD align 0x4000 or 0x10000 (libapp, libflutter, libmaplibre, libsqlcipher, libmlkit_google_ocr_pipeline, libdartjni, libdatastore_shared_counter). targetSdk 36, minSdk 26, `allowBackup=false`, release signing fails closed, CI uses `--obfuscate`. | None. | None. | - | V |

Permission-to-use map (aapt2 dump of the shipped APK vs code):

| Permission | Used by | Verdict |
|---|---|---|
| INTERNET | api, tiles, Open Data | needed (V) |
| ACCESS_NETWORK_STATE | MapLibre native (plugin) | needed, not referenced by app code (I) |
| ACCESS_FINE/COARSE_LOCATION | geolocator, WifiRttBridge | needed (V) |
| FOREGROUND_SERVICE, FOREGROUND_SERVICE_LOCATION | geolocator foreground service while guiding (foreground_location.dart) | needed (V) |
| ACCESS_WIFI_STATE, CHANGE_WIFI_STATE | WifiRttBridge scan/startScan | needed (V) |
| NEARBY_WIFI_DEVICES (neverForLocation) | nothing | AM2 |
| BLUETOOTH (<=30), BLUETOOTH_CONNECT | bluetooth_auto_pin_service.dart:56, MainActivity bondedDevices | needed (V) |
| ACTIVITY_RECOGNITION, gms ACTIVITY_RECOGNITION | activity_recognition_service.dart:31, ActivityTransitionReceiver | needed (V) |
| POST_NOTIFICATIONS, SCHEDULE_EXACT_ALARM, RECEIVE_BOOT_COMPLETED, VIBRATE, WAKE_LOCK | flutter_local_notifications / workmanager | needed via plugins (I) |
| CAMERA | nothing needed | AM1 |
| androidx.car.app.MAP_TEMPLATES | Car App (POI category) | needed (V) |

### 2f. Test gaps (concrete untested behaviours)

| ID | Sev | Gap | Fix | Eff | Tag |
|---|---|---|---|---|---|
| T1 | high | No real SQLite in the Dart suite: `sqflite_common_ffi` is not in dev_dependencies, `LocalCurbDb.open` is never called by any test, and only `security_hardening_test.dart` imports sqflite (for types). Untested: first-launch copy + `seed_rev` double copy (P8), schema-version probe/recopy, `segmentsNear` bbox/ordering/limit, `rulesForSegments` with more than 400 ids (chunk boundary), `listVault` kind filter, `installPack` rollback and `restoreBundled`, `importPack` validation, `switchPack`/`followLocation`, `applyDelta`, user-DB `onCreate`. | Add `sqflite_common_ffi`, run against the real 12,104-segment asset seed in /tmp copy. | M | V |
| T2 | medium | Kotlin: only CarScreensTest and CarFormatTest. Untested: Bluetooth/Activity queue age cutoff (30 min) and corrupt JSON (E5), `AutomotiveState.drainPending`/`wipe`, MainActivity `wipeLocalData` "true only when all verified" semantics, WifiRttBridge, widget provider (only a shell check in tools/gaps). | Robolectric tests (already a testImplementation). | M | V |
| T3 | medium | iOS CarPlay (322 lines Swift) and Runner have no tests (`RunnerTests.testExample` is empty). | XCTest/Swift Testing for scene lifecycle and template building (needs macOS CI). | M | V |
| T4 | medium | Nav: no test that `_drawRoute` is not invoked per GPS fix (P1); no router/graph time budget on long trips (only A* vs Dijkstra correctness, routing_test.dart:40); `RoadGraph.fromBytes` has no bounds checks and no truncated/corrupt-file test (a bad asset would throw RangeError inside `NavData.load`); no test that FixRate is applied (P2). | Widget test with a counting fake map controller; perf test with a wall-clock budget; corrupt-bytes test. | M | V |
| T5 | medium | `no_silent_catch_test` blind spots (E1): `on X {}`, `onError:`, `catchError`. | See E1. | S | V |
| T6 | medium | Backend: no test for Range handling, the Range cap bypass (D2) or starlette-level DoS; test_security_controls covers rate limits and installs only. | pytest with `Range: bytes=1-` twice, assert 429; header-size limit test. | S | V |
| T7 | low | No test file references: features/map/find_car_screen.dart (300), onboarding/profile_lock_sheet.dart (229), map/experience/transit_renderer.dart and kerb_renderer.dart (map call sequences), core/transit/transit_pack.dart, core/voice/voice_readout.dart, core/storage/sqlcipher_gateway.dart, lib/main_web.dart. (By basename scan; find_car.dart logic is tested separately.) | Add widget/fake-controller tests. | M | V |
| T8 | low | No `integration_test`/startup timing test; engine purity is enforced only by a shell gate, no Dart test of the import graph (A1). | Add both. | M | V |

### 2g. Localisation / UX leaks seen in passing

| ID | Sev | file:line | What | Fix | Eff | Tag |
|---|---|---|---|---|---|---|
| L1 | low | features/** (about 155 literal `Text('Capital...')`, `label:`, `tooltip:` strings; 36 in settings_registry.dart, 9 each in sr311_tracker_screen, receipt_vault_screen, privacy_section, map_guide, car_missing_screen); session_controller.dart:284, 370, 380 etc. ('Voice readout is on.', 'Routing to curb $id', 'Live overrides updated', 'No location fix...') and `announceSession` speech | App ships 7 locales (build.gradle resourceConfigurations), but these strings are English-only; the TTS lines are not localised either. | Run tools/i18n/scan_strings.py as a gate; move strings to ARB. | M | V (regex count approximate) |

---

## 3. Dependency tables

### 3a. Flutter/Dart direct dependencies (versions from pubspec.lock; dates, licences, advisories from pub.dev API, 2026-12-02)

No pub.dev advisory applies to any locked version. Advisories that exist: archive (GHSA-9v85-q87q-g4vg, GHSA-r285-q736-9v95, fixed in 3.3.8, locked 4.7.1), http (GHSA-4rgh-jx4f-qfcq, fixed 0.13.3, locked 1.6.0), shared_preferences_android (GHSA-3hpf-ff72-j67p, fixed 2.3.4, locked 2.5.5): all **not affected** (V).

| Package | Locked (published) | Latest | Licence | Maintenance | Needed? | Lighter / built-in alternative | Verdict |
|---|---|---|---|---|---|---|---|
| maplibre_gl | 0.28.1 (2026-11-24) | 0.28.1 | BSD-3 | active, low downloads (188k/30d) | yes (map) | none practical | keep; see P10 |
| sqflite | 2.4.6 (2026-11-10) | same | BSD-2 | active | seed/transit packs | `sqflite_sqlcipher` can open plain DBs | candidate to merge into one SQLite plugin (M-D4) |
| sqflite_sqlcipher | 3.4.1 (2026-08-04) | same | MIT | active; uses net.zetetic:sqlcipher-android 4.10.0 | yes (user DB at rest) | none | keep |
| path | 1.9.1 | same | BSD-3 | stable (Dart team) | yes | - | keep |
| path_provider | 2.1.6 | same | BSD-3 | active | yes | - | keep |
| flutter_secure_storage | 9.2.4 (2025-01-09) | 11.2.0 | BSD-3 | active, 2 majors behind | yes (SQLCipher key, photo key) | none | upgrade (M-D1) |
| crypto | 3.0.8 | same | BSD-3 | stable | yes (sha256) | `cryptography` also has SHA-256 | keep (transitive anyway) |
| shared_preferences | 2.5.6 | same | BSD-3 | active | nav prefs, API caps | settings DB already exists | consolidate stores (A4); low priority |
| uuid | 4.6.0 | same | MIT | active | 4 files | 10-line `Random.secure` v4 helper | optional removal |
| geolocator | 14.0.2 (2025-07-02) | 14.1.2 | MIT | active | yes | - | patch bump |
| permission_handler | 12.0.3 (2026-06-01) | 13.0.2 | MIT | active | 2 requests only (bluetoothConnect, activityRecognition) | the existing `com.bronxcurbwatch/bluetooth` and `/activity` MethodChannels | remove (M-D3) |
| flutter_local_notifications | 18.0.1 (2024-11-11) | 23.0.4 | BSD-3 | active, 5 majors behind | yes | none | upgrade with alarm tests (M-D2) |
| workmanager | 0.10.10 (2026-09-07) | same | MIT | active | plate watch (12 h) | none built-in | keep |
| timezone | 0.10.1 (2025-04-28) | 0.11.2 | BSD-2 | active | override_state.dart only (NYC clock) | `latest_10y.dart` data set (smaller) | bump; trim data (M-D6) |
| google_mlkit_text_recognition | 0.15.1 (2026-02-03) | 1.0.3 | MIT | active, 1.0 now out | yes (OCR); bundled model, libmlkit_google_ocr_pipeline.so 11 MB | unbundled Play-services model (smaller APK, needs download) | upgrade to 1.0.x |
| image | 4.13.1 | same | MIT | active | OCR preprocess in `compute` | - | keep |
| image_picker | 1.2.4 | same | Apache-2.0/BSD-3 | active | yes | - | keep; drop CAMERA permission (AM1) |
| pdf | 3.13.1 | same | Apache-2.0 | active | dispute PDF (1 file) | none | keep |
| share_plus | 10.1.4 (2025-01-14) | 13.3.1 | BSD-3 | active, 3 majors behind | share export/diagnostics | - | upgrade |
| http | 1.6.0 | same | BSD-3 | stable | yes | `dart:io HttpClient` (no advantage) | keep |
| url_launcher | 6.3.3 | same | BSD-3 | active | yes | - | keep |
| intl | 0.20.3 | same | BSD-3 | stable | required by gen-l10n | - | keep |
| flutter_tts | 4.2.5 (2026-01-05) | same | MIT | low activity (809k/30d) | voice readout (1 file) | - | keep; localise strings (L1) |
| cryptography | 2.9.0 (2025-11-21) | same | Apache-2.0 | active | Ed25519 verify + AES-GCM (2 files) | `cryptography_flutter` for native speed (P13) | keep |
| archive | 4.7.1 | same | MIT | active | data export zip (1 file) | - | keep |
| flutter_lints (dev) | 5.0.0 | 6.0.0 | BSD-3 | active | lint | - | bump |
| fake_async (dev) | 1.3.3 | same | Apache-2.0 | stable | tests | - | keep |

Transitive notes (V from `dart pub outdated`): `js` 0.6.7 is discontinued (pulled only by `flutter_secure_storage_web`, not in the Android build); `flutter_secure_storage_macos` 3.1.3 is discontinued (superseded by `_darwin`; resolved by the M-D1 upgrade). `flutter_secure_storage` 9.2.4's Android build pulls `androidx.security:security-crypto:1.1.0-alpha06` and `tink-android:1.9.0` (read from the plugin's android/build.gradle, V): that Jetpack library is alpha/deprecated.

Dependency findings:

| ID | Sev | Finding | Fix | Eff | Tag |
|---|---|---|---|---|---|
| M-D1 | medium | `flutter_secure_storage` 9.2.4 protects the SQLCipher key and photo key on an alpha, deprecated EncryptedSharedPreferences stack. | Upgrade to 10/11 with a migration test on a device that has data from 9.x (verify the plugin's auto-migration; confirm `UserDbMigrator` still opens the DB). | M | V (plugin gradle); migration behaviour I |
| M-D2 | medium | 5 majors behind on `flutter_local_notifications` (18 to 23), 3 on `share_plus`, 1 each on `permission_handler`, `google_mlkit_text_recognition`, `timezone`; no advisories. Alarm scheduling (`alarm_scheduler.dart`) is the risky one. | Upgrade one at a time behind the alarm/notification tests; add Dependabot (D3). | M | V |
| M-D3 | low | `permission_handler` is used only at bluetooth_auto_pin_service.dart:56 and activity_recognition_service.dart:31. | Request those two permissions through the existing native channels, drop the plugin. | S | V |
| M-D4 | low | Two SQLite engines linked (system sqflite for the packs, SQLCipher for the user DB): libsqlcipher.so is 5.2 MB. | Open the packs with `sqflite_sqlcipher` (no password) and drop `sqflite`; measure. Not urgent. | M | V (sizes), I (benefit) |
| M-D5 | low | CI builds a universal `flutter build apk --release` (build.yml:123, no `--split-per-abi`); the shipped sandbox APK is arm64-only at 70.9 MB (seed 33.6 MB + two nav graphs 20.3 MB are 77% of the data payload). | Ship an AAB / split ABIs; consider gzip-ing graphs (APK already deflates) and packing the seed as a download-on-first-run pack. | M | V |
| M-D6 | low | `timezone/data/latest.dart` embeds the whole tz database for a single zone. | Use `latest_10y` or a hand-rolled NYC rule table with the engine's test vectors. | S | I |

### 3b. Android native (android/app/build.gradle)

| Library | Version | Notes |
|---|---|---|
| androidx.car.app:app | 1.7.0 | needed (Android Auto); PG1 |
| com.google.android.gms:play-services-location | 21.3.0 | needed (Activity Recognition); 21.4.0 exists (V, Google Maven) |
| androidx.core:core-ktx | 1.15.0 | needed; latest not verified |
| desugar_jdk_libs | 2.1.4 | required by flutter_local_notifications |
| robolectric 4.14.1, junit 4.13.2, androidx.test:core 1.6.1 | test only | newer robolectric exists (4.19-beta); not needed |
| AGP 9.3.1, Kotlin 2.4.20, Gradle 9.5.0 | build | current for this date range (I); `android.builtInKotlin=false`/`newDsl=false` flags in gradle.properties are opt-outs that will eventually be removed (I) |

### 3c. Backend (backend/requirements.txt), versions from OSV/PyPI

| Package | Pinned (released) | Latest (date) | Licence | Needed? | Advisories on the **resolved** version | Verdict |
|---|---|---|---|---|---|---|
| fastapi | 0.115.6 (2024-12-03) | 0.165.0 (2026-11-18) | MIT | yes | none itself, but caps starlette at <0.42 | upgrade (D1) |
| starlette (transitive) | 0.41.3 (2024-11-18) | 1.10.0 | BSD-3 | yes | **14** (FileResponse Range DoS, multipart DoS, Host validation, ...) | D1 |
| uvicorn[standard] | 0.34.0 (2024-12-15) | 0.55.0 | BSD-3 | yes; extras not | none | trim extras (D5) |
| httpx | 0.28.1 (2024-12-06) | 0.29.0 | BSD-3 | yes (NWS/MLB/NYC calendar fetch) | none | keep |
| pydantic | 2.10.4 (2024-12-18) | 2.14.4 | MIT | yes | none | bump |
| pyproj | 3.7.0 (2024-10-01) | 3.8.0 (needs Python >=3.12) | MIT | ETL only | none | move to ETL requirements |
| cryptography | `>=43,<51` | 51.0.0 (2026-12-02) | Apache-2.0 OR BSD-3 | yes (Ed25519 signing) | resolved 50.0.1 in sandbox: none found; floor 43.0.0 has 11 | floor >=48.0.1 (D3) |
| pytest (dev) | 8.3.4 | 9.2.0 | MIT | dev | 2 (tmpdir) | dev only |
| h11 0.16.0, anyio 4.15.1, idna 3.20, certifi 2026.10.18, python-dotenv 1.2.3 (installed in sandbox) | unpinned | - | - | transitive | none at installed versions | lock with hashes (D3) |

---

## 4. Top 15 fixes in priority order

1. **D1 + D2**: upgrade fastapi/starlette (>= 0.49.1) and close the `Range: bytes=1-` cap bypass; add the pytest. (M + S)
2. **P1**: stop rebuilding and resending the route GeoJSON on every GPS fix; redraw only on plan/phase change, throttle the camera. (S, biggest battery win)
3. **P2 + X1**: wire `FixRate` (or delete it), drop to `LocationAccuracy.high`, adaptive filter/interval. (M)
4. **T1**: add `sqflite_common_ffi` and real-SQLite tests of `LocalCurbDb` (open, segmentsNear, rulesForSegments chunking, installPack rollback). Do this before touching P6/P8/P14. (M)
5. **P8**: set `seed_rev` after the first copy so a fresh install copies 33.6 MB once. (S)
6. **P6 + P7**: SQL `WHERE kind IN`, cache paper-sign rules, lifecycle-gate/skip-if-unchanged the 60 s tick, batch the per-curb estimate path and remove the duplicate `permitsFor`. (S to M)
7. **A1**: make the engine truly pure: inject text via `EvalInput`, clean `models/`, extend the gate to follow `../models` imports. (L)
8. **E1 + T5**: extend `no_silent_catch_test` to `on X {}`, `onError:` and `catchError`, then log or mark the 38 handlers. (S)
9. **E2**: log and surface MeterDriftGuard stream failure; document that it only runs while visible (or give it a foreground service). (S)
10. **P3**: de-allocate the router hot loop, reuse scratch buffers, run preview/reroute in an isolate, show "Rerouting" before blocking. (M)
11. **P4 + P9 + P5**: move graph parse and index to an isolate with CSR adjacency; parallelise and defer boot work; release the walking graph. Measure first on a mid-range phone. (M)
12. **AM1 + AM2 + PG1**: remove CAMERA and NEARBY_WIFI_DEVICES, delete the blanket `androidx.car.app.**` keep rule, rebuild and run the Car tests/DHU. (S)
13. **D3**: hash-locked requirements, `cryptography>=48.0.1`, `pip-audit` and Dependabot in CI. (S)
14. **M-D1 (then M-D2)**: upgrade `flutter_secure_storage` with a data-migration test, then the other lagging plugins one at a time. (M)
15. **T2 + E5 + Q3**: Robolectric tests for the three persisted event queues and a shared guarded `PersistedEventQueue`. (M)

---

## 5. Things I could not verify

- **All timing and battery claims on a phone.** Only measured number: graph decode 234 ms + geocoder index 177 ms on this desktop VM (debug JIT test). Boot time, A* time, reroute time, redraw cost, battery draw, heap per graph (P5 is an estimate) are INFERRED.
- **Starlette exploitability on the deployed config.** Versions and advisories are verified; whether Fly's proxy normalises Range headers, or which other advisories (Host header) matter given PUBLIC_BASE_URL, is not.
- **flutter_secure_storage 10/11 data migration** behaviour on existing installs; **Android Auto host allowlist** behaviour with a custom list; **Play policy** consequences of `neverForLocation` and CAMERA; whether `hosts_allowlist_sample` is considered production-safe by Google.
- **R8 numbers (PG1)** come from `mobile/build/app/outputs/mapping/release` (mapping dir timestamp Dec 2 04:37) while the shipped APK is from 19:11; counts may differ slightly. Safety of removing the keep rule needs a rebuild + Car tests.
- **Not run:** full Flutter suite, backend pytest, Gradle build, Kotlin/Robolectric tests, iOS build (no macOS), CarPlay, the `no_silent_catch_test` itself (I replicated its logic by script instead), Android Auto on a Desktop Head Unit.
- **Concurrency hazards (P14)** in pack swap and the plate-watch background isolate opening the SQLCipher DB while the main isolate has it open: read from code only; no real SQLite harness exists (T1).
- **MeterDriftGuard background behaviour (E2)**: Android location delivery to a backgrounded app without a foreground service is from platform knowledge, not observed.
- **Duplicated statutory-holiday logic** between backend/api/main.py:134-190 and the Dart `override_state`/`asp_calendar_data` is suspected, not diffed.
- **Python 3.12.8 patch gap (D4)** not enumerated against CVE lists. Latest androidx.car.app / core-ktx versions not retrieved.
- **ETL scripts** (backend/etl, 3.1k lines) and `tools/` Python were not audited line by line; backend/api/hardening.py and report_guard.py were only skimmed.
