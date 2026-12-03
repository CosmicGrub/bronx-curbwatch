# Bronx CurbWatch - Security, Privacy and Licence Audit (audit2)

Date: 2026-12-02. Scope: /home/claude/bronx-curbwatch at HEAD d6d3519 (Flutter app v0.11.0, FastAPI backend never deployed, ETL, Kotlin/Swift native). The repo was treated as read-only; this file is the only write.
Evidence tags: VERIFIED = confirmed in code, the built release APK, a tool run or an anonymous API call. INFERRED = reasoned from code or documentation, not run on a device or network.
Secrets: none are reproduced here. `mobile/android/key.properties` holds plaintext passwords; they are redacted.

---

## 0. Headline findings

1. **The GitHub repo CosmicGrub/bronx-curbwatch is PUBLIC** (anonymous API: private=false, visibility=public, no licence; HEAD equals local HEAD). SECURITY_PLAN action #1 ("confirm the repo is private") fails. VERIFIED.
2. **The nc67-uf89 plate lookup is live code** (foreground dialog plus a 12-hourly background watch) on a dataset the owner's data rules ban. The plate and state travel in a GET query string. VERIFIED.
3. **The built release APK is signed with a sandbox-generated key** (CN=Bronx CurbWatch, O=CosmicGrub), and its fingerprint is pinned in `tools/signing/release-cert.sha256`. It must never become a store release key. VERIFIED.
4. **The privacy policy overstates in several places**: the "30 minute hand-off queues" claim, "coordinates removed from the diagnostic log", "no tracking SDK" (ML Kit), and "anonymous counts". It also omits the ParkNYC and 311 hand-offs and the clipboard copies. See section 1.2.
5. **Backend Starlette 0.41.3 (forced by fastapi 0.115.6) has reachable CVEs**, notably CVE-2025-62727 (Range-header DoS on the unauthenticated `/v1/packs/download`). Fix means a FastAPI upgrade. VERIFIED (OSV run 2026-12-02).
6. **k>=5 is enforced only on the admin endpoint.** The public `GET /v1/reports` confirms at 3 reporters, and the public `GET /v1/pulse/departures` has no k floor. VERIFIED.
7. **CI exposes signing passwords to the whole `flutter build` step** on main, tags and dispatch, and Actions are pinned to tags, not SHAs. VERIFIED.
8. **No LICENSE or NOTICE file.** Dependencies are permissive; NYC data licence status needs a written confirmation.

---

## 1. Network calls versus the privacy policy

### 1.1 Network inventory (mobile/lib, backend)

| # | Host | Where | Data sent | TLS | Timeout | On failure |
|---|---|---|---|---|---|---|
| N1 | data.cityofnewyork.us (i6b5-j7bu street closures) | `core/sync/nyc_open_data.dart` L61-66, `core/nav/live_feeds.dart` | Keyless GET, fixed query; no user data | https | 12 s | Returns empty, app keeps the bundled data |
| N2 | data.cityofnewyork.us **nc67-uf89 plate lookup** | `nyc_open_data.dart` L114-129 | `$where=plate='P' AND state='ST'`, `$order` summons DESC, `$limit` 200 in the URL query | https | 15 s | Error is surfaced and no result is stored |
| N3 | data.cityofnewyork.us (311, erm2-nwe9) | `nyc_open_data.dart` L136-142 | Fixed query | https | 15 s | Empty |
| N4 | api.weather.gov | `core/nav/live_feeds.dart` L63-67 | `/points/{fixed borough point}`, then `Uri.parse(forecastHourly)` fetched with no host validation | https | 6 s | No weather shown |
| N5 | geosearch.planninglabs.nyc | `core/sync/geosearch.dart` | Typed text only (clipped to 200 chars); no focus point. Nav search debounced 250 ms | https | 8 s | 10 s cooldown after a 429 |
| N6 | tiles.openfreemap.org | `main_web.dart`, `map_basemap.dart` | Tile and style requests; reveal the viewed area and the IP | https | MapLibre defaults | Blank basemap |
| N7 | `CURBWATCH_API` (backend, only when the define is set): GET overrides, manifest, pack | `core/sync/curbwatch_api.dart` | None beyond the IP | Scheme not checked in Dart (cleartext blocked by the Android and iOS defaults) | 6 s, 8 s, pack 20 s first byte, 30 s stall, 10 min cap | Falls back to the bundled pack; the pack is size and SHA-256 verified |
| N8 | Backend POST `/v1/installs` | same | install_id | as N7 | as N7 | Retried later |
| N9 | Backend POST `/v1/reports` | same | segment_id, kind, reporter hash; header X-Install-Token; only with the opt-in | as N7 | 429 handling with jitter; daily caps persisted | Queued or dropped |
| N10 | Backend POST `/v1/pulse/departures` | same | Block and 5-minute bucket; opt-in | as N7 | as N7 | Dropped |
| N11 | Backend GET `/v1/reports` | `session_controller.dart` L274-277 | None; gated by shareDepartures. `recentDepartures` has no caller (dead code) | as N7 | as N7 | Ignored |
| N12 | spothero.com, parkwhiz.com (external links) | `reservation_links.dart` | lat/lng to 6 decimals (the destination, or the segment centre, which is in practice the user's location) | https via browser | n/a | n/a |
| N13 | parknycapp.com, Play Store, App Store | `pay_for_parking.dart` | Zone number copied to the clipboard | https | n/a | n/a |
| N14 | portal.311.nyc.gov | `report_311_sheet.dart` | Clipboard text includes street and block lat/lng to 6 decimals | https | n/a | n/a |
| N15 | Google Maps, Apple Maps | `walk_back.dart`, `car_missing_screen.dart` | The car's lat/lng | https | n/a | n/a |
| N16 | nyc.gov links | `tow_pound.dart` | None | https | n/a | n/a |

Fully offline: `core/nav/geocoder.dart` and the transit pack.
`tools/audit/host_exceptions.txt` lists api.weather.gov as backend-only, but the app calls it directly (VERIFIED). The policy covers this.
Plain-HTTP and TLS pinning: none; system trust store only. Pinning is not warranted for public data hosts. For the backend, the pinned Ed25519 manifest key protects the content.

### 1.2 Policy mismatch list (docs/PRIVACY_POLICY.md versus code)

| ID | Policy statement | Reality | Severity | Tag |
|---|---|---|---|---|
| M1 | "Short-lived (30 minute) hand-off queues for Android Auto/CarPlay" | Only the pending queue has a 30-minute TTL. `auto/AutomotiveState.kt` L96-165 keeps nearby curbs, the last user lat/lng and the parked-session lat/lng indefinitely in plaintext SharedPreferences "curbwatch_auto". iOS `CarPlaySceneDelegate.swift` L77-105 uses UserDefaults (backed up by default). The wipe clears them. | Medium | VERIFIED (Android), INFERRED (iOS backup) |
| M2 | "Coordinates are removed from the diagnostic log" | `scrubSensitive` (`diagnostics/safe_error.dart`) strips URLs, plate=/state=/where=, sqflite args and query strings, with no coordinate regex. Only the source greps in `tools/verify_all.sh` guard this. | Medium | VERIFIED |
| M3 | "No tracking SDK" | Bundled ML Kit text recognition 16.0.1 ships `MlKitInitProvider` and component discovery, and telemetry classes are in the dex. Google Play services Location and Activity Recognition are used. Traffic capture needed to confirm what is sent. | Medium | INFERRED |
| M4 | Server row: anonymous counts | Stored reports are pseudonymous (keyed hash plus hour). The server keeps keyed daily IP hashes in `ip_daily`. The hosting edge (Fly or Render) may keep raw IPs; the policy is silent. | Medium | VERIFIED |
| M5 | Coordinates sent for address search | Only typed text is sent (N5). The policy is wrong in the safe direction; fix the wording. | Low | VERIFIED |
| M6 | Public datasets "street work, meters" | The app fetches only closures live; meters come in the bundle. | Low | VERIFIED |
| M7 | Hand-offs not listed | ParkNYC (N13), 311 (N14), SpotHero and ParkWhiz (N12), Google and Apple Maps (N15), and the clipboard copies are not mentioned. | Medium | VERIFIED |
| M8 | Permission list | Omits FOREGROUND_SERVICE, FOREGROUND_SERVICE_LOCATION, FOREGROUND_SERVICE_SHORT_SERVICE, SCHEDULE_EXACT_ALARM, CHANGE_WIFI_STATE and NEARBY_WIFI_DEVICES. | Low | VERIFIED |
| M9 | Bluetooth | The car stereo MAC address is stored in plaintext prefs (`BluetoothAclReceiver.kt`). Disclosed only as "the device you chose". | Low | VERIFIED |
| M10 | Placeholders | `[date]`, `[email]`, `[operator]` are unfilled. The policy cannot be published as is. | Medium | VERIFIED |
| M11 | Plate lookup | If the lookup stays, the policy must say that the plate and state go to NYC Open Data and Socrata logs. See section 3. | High | VERIFIED |

Matches (VERIFIED): the SQLCipher claim (code plus `libsqlcipher.so` in the release APK, but no on-device round trip was run), photos fail closed (`photo_vault.dart`), background location removed (APK manifest), reports gated by the opt-in, weather at a fixed point, transit offline.
A stale comment in `vault/photo_geotag.dart` says the DB row is not encrypted.

---

## 2. On-device storage

| Item | State | Tag |
|---|---|---|
| User DB | SQLCipher (sqflite_sqlcipher 3.4.1, sqlcipher-android 4.10.0). Key is 64 hex chars (`curbwatch.db_key.v1`) in flutter_secure_storage (Android Keystore-backed EncryptedSharedPreferences; iOS first_unlock_this_device). | VERIFIED |
| Photo vault | AES-256-GCM, "CWP1" format, Keystore-held key `curbwatch.photo_key.v1`. No AAD binding, so files can be swapped between slots. Legacy plaintext files are accepted and migrated. Fails closed without the key. | VERIFIED |
| Install token | `curbwatch.install_token.v1` in secure storage | VERIFIED |
| Defaults | `geotagPhotos` and `parkRecord` default ON (`app_settings.dart` L187). That builds a location history, now inside SQLCipher. | VERIFIED |
| Exports | zip, PDF, CSV are plain files shared via share_plus, swept at launch | VERIFIED |
| Backup | `allowBackup=false`, `fullBackupContent=false`. `data_extraction_rules.xml` excludes sharedpref and database but not the "file" domain (photo vault; defence in depth only, since the photos are encrypted). | VERIFIED |
| FLAG_SECURE | Vault, 311 tracker and profile lock screens via `ScreenSecurity`. Map and nav screens are not covered. iOS blur cover in `SceneDelegate.swift` (never compiled). | VERIFIED |
| Lock-screen notifications | `curb_urgent` (street name, summons number, due date) and `curb_ongoing` (parked status) use `NotificationVisibility.public`. Prompts and `CarStopNotifier` are private. The plate-watch channel uses the default. A home-screen widget shows "Parked: <street>". | VERIFIED |
| Logs | `CrashLog` is local-only, capped at 200 KB with rotation, and shareable. `debugPrint('...$e')` still reaches logcat in release (`alarm_scheduler.dart` L296/L316, `prompt_notifier.dart` L205/L230/L250, `session_controller.dart` L395, `automation_service.dart` L359). `FlutterError.onError` calls `previous`. | VERIFIED |
| Wipe (`data_wipe.dart`) | Clears the DB, photos, key, secrets, temp files, native prefs and the crash log. It does not clear the MapLibre ambient tile cache, which holds the URLs of viewed areas. | VERIFIED / INFERRED (cache) |
| Clipboard | `settings_registry.dart` L1188 (settings JSON, no PII), `report_311_sheet.dart` (street plus lat/lng), `pay_for_parking.dart` (zone number). No auto-clear. | VERIFIED |
| TTS | flutter_tts may use a network voice | INFERRED |
| iOS privacy manifest | `PrivacyInfo.xcprivacy` is absent while Swift uses UserDefaults. App Store rejection risk. | VERIFIED |

---

## 3. The nc67-uf89 plate lookup

**What the code does (VERIFIED).** `lookupPlate` (`nyc_open_data.dart` L114-129) sends a keyless GET to data.cityofnewyork.us with `$where=plate='P' AND state='ST'`, `$order=summons_number DESC`, `$limit=200`, and a 15 s timeout. The plate is in the URL. The UI is a dialog in `features/vault/receipt_vault_screen.dart` (about L353-420) that uses `c.profile.licensePlate`, so a user looks up only the plate in their own locked profile. Consent is `plate_lookup_ok` (default false, `settings_registry.dart` about L590). Gating is in `automation_service.dart` L132 and L225-250. `core/sync/plate_watch.dart` registers a WorkManager periodic task (12 h, 1 h initial delay) that repeats the lookup in a background isolate and notifies on new open summonses. Results (plate, summons numbers, amounts) go into the vault and into notifications.

**Why it conflicts.** `tools/data/secure_data.py` lists nc67-uf89 in `BANNED_IDS`. `research/DATA_PIPELINE_REVIEW.md` and docs/MASTERFILE.md L653-665 record the owner decision: "plate lookup queries banned nc67-uf89: remove or replace with a redirect". The dataset is also non-representative (77% of rows lack hearing status), so the feature can show wrong status.

**Data flow.** App -> Socrata edge/CDN -> Socrata logs. The plate and state are in the URL and can appear in CDN logs, proxies and Wi-Fi captive logs (TLS hides them on the wire). Nothing goes through the CurbWatch backend. The ETL (`add_ticket_risk.py`) uses only the FY "Parking Violations Issued" datasets with aggregate group-by output, and stores no plates.

| Option | What changes | Pros | Cons |
|---|---|---|---|
| A. Remove the lookup and the watch | Delete `lookupPlate`, `plate_watch.dart`, the dialog, the consent setting and the automation gating; update the policy | Cleanest posture. Complies with the owner rule. Removes a background network job. | Loses the ticket-watch feature |
| B. Redirect to NYC DOF's own "look up a ticket" page | Replace the dialog with a link (and optionally copy the plate to the clipboard) | No plate leaves the app. Official source and accurate status. Small change. | User retypes the plate. No watch or notifications. Opens the browser. |
| C. Keep it behind explicit consent | Keep the feature; move to POST or a short URL; add an app token; disclose it in the policy | Keeps the feature | Violates the owner's rule, so it needs a written exception. Dataset quality is poor. Still leaks the plate to a third party. |

**Recommendation.** Option B (or A if the owner wants zero plate handling). Do this before any release, and before the policy is published.

---

## 4. Licence audit

### 4.1 Dart packages (from the pub cache)

| Licence | Packages |
|---|---|
| BSD-3 | http, path_provider, share_plus, url_launcher, flutter_secure_storage, intl, maplibre_gl, flutter_local_notifications, shared_preferences, crypto, timezone, qr, and similar |
| BSD-2 | sqflite family |
| MIT | geolocator, permission_handler, flutter_tts, workmanager, image, archive, uuid, bidi, petitparser, google_mlkit_* wrappers |
| Apache-2.0 | cryptography, pdf, barcode, image_picker, clock, fake_async, material_color_utilities |
| MPL-2.0 | dbus, geoclue, gsettings: Linux-only transitives, not shipped on Android or iOS |
| Unverified here | sqflite_sqlcipher (not in the pub cache; the wrapper is believed MIT) |

### 4.2 Native and proprietary runtime components

| Component | Licence | Note |
|---|---|---|
| net.zetetic sqlcipher-android 4.10.0 | SQLCipher Community Edition, BSD-style, "Copyright (c) 2008-2026, ZETETIC, LLC" | Zetetic requires its licence text and copyright in the app UI or docs. Also credit SQLite (public domain) and OpenSSL. |
| Google ML Kit text recognition 16.0.1 (bundled model) | Google ML Kit terms (proprietary) | Not open source. Telemetry question (M3). |
| play-services-location 21.3.0 | Google terms | Proprietary |
| MapLibre native Android SDK 13.7.1 | BSD-2 | |
| androidx car.app 1.7.0, work-runtime | Apache-2.0 | |
| MaterialIcons-Regular.otf | Apache-2.0 | The only bundled font or icon file; no custom fonts. The web preview may fetch fonts at runtime (INFERRED). |

Flutter's NOTICES bundle and `showLicensePage` exist, with credits text in `settings_registry.dart` L1340-1351. Native library notices are likely missing from it (INFERRED).
No LICENSE or NOTICE in the repo. A stray `opencc_python_reimplemented-0.1.7-py2.py3-none-any.whl` (Apache-2.0, committed in d270d6b) sits at the repo root with no explained origin; remove it or document it.

### 4.3 Python (backend and ETL)

fastapi MIT, uvicorn BSD-3, httpx BSD-3, pydantic MIT, pyproj MIT (bundled PROJ MIT), cryptography Apache-2.0 or BSD-3, pytest MIT (dev). Transitives: starlette BSD-3, anyio MIT, certifi MPL-2.0 (a data file in the image, not linked). All compatible with an MIT or Apache-2.0 release.

### 4.4 Tiles, data and terms

| Source | Terms | Action |
|---|---|---|
| OpenFreeMap tiles | Attribution "© OpenMapTiles, Data from OpenStreetMap" (MapLibre adds it; the OpenFreeMap part is optional). Commercial use allowed, no key. Offline downloads limited to 3000 tiles and 50 MB; automated scraping prohibited. | Keep the attribution visible. Do not bulk-prefetch tiles. |
| NYC Open Data | Terms page (fetched): informational, no warranty, no explicit licence or attribution text. NYC.gov terms: "All rights reserved", agency permission for City IP, no open-data reuse language. The repo's `licence_note` says "NYC Open Data TOU". | Get a written or legal confirmation before redistributing derived datasets. Attribute NYC OpenData. |
| NWS (api.weather.gov) | Public domain. Do not imply endorsement or modify and present as official. Keep requests modest, retry at most once per minute; may block IPs. | Set a real User-Agent contact (the repo ships `ops@example.com`). |
| MTA | Masterfile L531: host data on a non-MTA server, do not modify or delete it, say it came from MTA, no logos or bullets, no implied accuracy. | The transit pack must follow these. Add a not-affiliated line. |
| Pack data | signs nfid-uabd, hydrants 5bgh-vtsn, meters e7yp-wx55, permits tqtj-sjs8, linknyc s4kf-3yrf, garages w7w3-xahh (DCWP business licence data), ticket_risk aggregates from pvqr-7yc4 (`bronx_curbs_seed.db`, 12,104 segments) | Garages include business licence data; check for personal names. |
| Nav graphs | `nyc_roads.cwg` and `nyc_walk.cwg` from NYC LION centerline inkn-q76z (no OSM). Clearances: FHWA NBI 2025 (public domain) plus NYC truck routes jjja-shxy. `speed_profile.json` from DOT i4gi-tjb9. `tolls.json` from agency pages (facts). | |
| OSM, ODbL, Mapillary | Nothing shipped except through the OpenFreeMap tiles | Do not mix ODbL rows into the aggregates. |

Release options: code under MIT or Apache-2.0 is compatible with all the permissive dependencies (ML Kit and Play services remain proprietary runtime dependencies). Aggregates may be CC0 or CC BY, once NYC's licence status is confirmed.

### 4.5 Ready-to-paste NOTICE / credits block

```
Bronx CurbWatch
Copyright (c) <year> <owner>. Licensed under <MIT or Apache-2.0> (see LICENSE).

Not affiliated with, endorsed by, or sponsored by the City of New York, NYC DOT,
NYC DOF, the MTA, or the National Weather Service. Parking rules shown are
informational; always read the posted sign.

DATA
- NYC Open Data (City of New York): street signs, hydrants, parking meters,
  street-work permits, LinkNYC, garages (DCWP), parking-violation statistics,
  LION street centerlines, truck routes, DOT speed data. Provided by the City
  of New York; no warranty. https://opendata.cityofnewyork.us/
- MTA (Metropolitan Transportation Authority): transit data, used under the
  MTA developer terms. Data originates from the MTA.
- U.S. Federal Highway Administration, National Bridge Inventory (public domain).
- National Weather Service forecasts (api.weather.gov), U.S. Government work.
- NYC Geosearch by NYC Planning Labs (geosearch.planninglabs.nyc).
- Map tiles: OpenFreeMap. (c) OpenMapTiles. Data from OpenStreetMap
  contributors (ODbL). https://openfreemap.org, https://openmaptiles.org,
  https://www.openstreetmap.org/copyright

SOFTWARE
- Flutter and Dart (BSD-3-Clause), (c) The Flutter and Dart Authors.
- MapLibre GL / MapLibre Native (BSD-2-Clause).
- SQLCipher Community Edition, Copyright (c) 2008-2026, ZETETIC, LLC (BSD-style
  licence). Includes SQLite (public domain) and OpenSSL (OpenSSL/SSLeay licence).
- sqflite (BSD-2-Clause), geolocator, permission_handler, flutter_tts,
  workmanager, image, archive, uuid (MIT).
- cryptography, pdf, barcode, image_picker (Apache-2.0).
- AndroidX Car App Library, WorkManager (Apache-2.0).
- Google ML Kit Text Recognition and Google Play services (proprietary; subject
  to the Google APIs and ML Kit terms).
- Material Icons (Apache-2.0), (c) Google.
- Backend: FastAPI (MIT), Starlette (BSD-3), Uvicorn (BSD-3), httpx (BSD-3),
  Pydantic (MIT), pyproj/PROJ (MIT), cryptography (Apache-2.0 or BSD-3).
Full texts: Settings > About > Licences, and the LICENSES file in the source.
```

---

## 5. Backend (backend/api/*.py, Dockerfile, fly.toml, render.yaml, docker-compose.yml)

**SQL injection.** None found. All queries are parameterised. The f-string SQL uses only literal table names (`main.py` L98, `report_guard.py` L154 and L177, `pack_manifest_sync.py` DELTA_TABLES). VERIFIED.

**Auth and tokens.**
- The install token is HMAC(install_id) with no expiry. Anyone can mint tokens for arbitrary ids. `verify_attestation` is a fail-closed placeholder (no Play Integrity or App Attest).
- Limits: installs 10/day per IP, reports 100/day per IP, 20/day per install, register bucket 5/min.
- One IP can create 3 to 5 distinct installs, so the public "confirmed" threshold (3) and the admin k=5 are reachable from a single network. Only per-IP Sybil resistance exists; "different networks" is not implemented.

**Public endpoints and k.**
- `GET /v1/reports` confirms at `REPORT_CONFIRM_AT=3` and exposes a `pending` count.
- k>=5 (`FLAGGED_MIN_REPORTERS=max(5,env)`) applies only to the admin-token `/v1/reports/flagged`, paged and with day-rounded times. There is no public_aggregates table and no noise.
- `GET /v1/pulse/departures` is public, needs no token and has no k floor, so a count of 1 reveals a departure at a block in a 5-minute bucket. POST has only the 6/min bucket.

**Signing and freshness.** Manifest, overrides and delta are Ed25519-signed with serial (epoch seconds) and valid_until (capped at NYC midnight, 10-minute skew). The app rejects stale serials and fails closed without a pinned key (the dev bypass is ignored in release). Production start is refused without `CURBWATCH_MANIFEST_SIGNING_KEY` unless `CURBWATCH_ALLOW_UNSIGNED=1`. The same key signs all three payload types with no domain separation (low). Manifest `download_path` derives from `PUBLIC_BASE_URL` or the Host header; the app ignores it and builds `/v1/packs/download/{boro}` itself.

**Rate limits and proxy.** Token buckets live in process memory, so they reset on restart and do not share across instances. Client IP trust depends on `CURBWATCH_TRUST_PROXY` with hops=1; Fly and Render behaviour is unverified. Uvicorn runs with `--no-access-log` and `--no-proxy-headers`; no raw IPs are stored.

**Hardening.** nosniff, DENY, CSP default-src 'none'; HSTS only via X-Forwarded-Proto; docs, /metrics and /openapi.json return 404 in production. Default CORS allows only localhost origins (regex). The pack-serving DB is unencrypted at rest (hashes and counters only). The placeholder contact `ops@example.com` ships in fly.toml, render.yaml and the compose NWS User-Agent.

**CVEs (OSV, run 2026-12-02).**
- fastapi 0.115.6 pins starlette <0.42, so starlette 0.41.3 is installed (VERIFIED), with 14 OSV advisories.
- Reachable: CVE-2025-62727 (FileResponse Range-header O(n^2) DoS, fixed in starlette 0.49.1) on the unauthenticated `/v1/packs/download`, which supports Range.
- Also CVE-2026-48710 (BadHost, fixed 1.0.1), CVE-2025-54121 (multipart, unused), and CVE-2026-54282, -54283, -48817 and -48818 (mostly not reachable).
- Fix: upgrade fastapi (the latest needs starlette >= 1.6.0). Until then, put a CDN or proxy in front of the pack route and strip or limit the Range header.
- Transitives are unpinned and requirements have no hashes. h11 0.14.0, anyio 4.7.0 and idna 3.10 have advisories, but the sandbox resolves h11 0.16.0 and anyio 4.15.1. `cryptography>=43,<51` is unpinned (sandbox 50.0.1).
- 0 OSV hits for fastapi, uvicorn, httpx, pydantic and pyproj at the pinned versions.
- 0 OSV hits for the key Dart (Pub) and Maven packages (sqlcipher-android 4.10.0, mlkit text-recognition 16.0.1, car.app 1.7.0, play-services-location 21.3.0, maplibre android-sdk 13.7.1, work-runtime). OSV Pub coverage is limited, so absence is weak evidence.
- The Dockerfile base image is pinned by digest (not built here).

---

## 6. Supply chain

| Area | Finding | Tag |
|---|---|---|
| Repo visibility | Public, no licence (see section 0). The "private proprietary layer" assumed in the SECURITY and DATA plans does not exist. No personal data found in the tree or any history commit (regex scans). | VERIFIED |
| Secrets in repo | None. `mobile/android/key.properties` exists on disk, is untracked and gitignored (`git ls-files` and `check-ignore`). It holds the store and key passwords (REDACTED). The keystore is `/home/claude/keys/curbwatch.jks` (mode 600, alias `curbwatch`, generated in the sandbox). | VERIFIED |
| Release APK | `mobile/build/app/outputs/flutter-apk/app-arm64-v8a-release.apk` (70.9 MB, v0.11.0), certificate CN=Bronx CurbWatch, O=CosmicGrub, SHA-256 1805352e82f2...8a98a38a, matching `tools/signing/release-cert.sha256`. Use Play App Signing with a separate upload key and update the pin on rotation. | VERIFIED |
| Actions pins | `.github/workflows/build.yml` uses tags: checkout@v4, setup-python@v5, setup-java@v4, upload/download-artifact@v4, cache@v4, and third-party subosito/flutter-action@v2 and reactivecircus/android-emulator-runner@v2. Flutter is pinned to 3.50.1. Permissions are contents: read. PRs get no secrets. | VERIFIED |
| Signing secrets in CI | On main, tags and dispatch the keystore is decoded and CURBWATCH_KEYSTORE_PASSWORD and KEY_PASSWORD are exported via GITHUB_ENV into the whole `flutter build` step, so every Gradle plugin and pub build script can read them. | VERIFIED |
| Other CI gaps | `flutter pub get` without `--enforce-lockfile`; no Gradle dependency-verification metadata; the gradle-wrapper distributionUrl has no sha256 and the wrapper jar comes from the SDK; no Dependabot or pip-audit; pip installs are unhashed. The ios-build job is continue-on-error and has never run. | VERIFIED |
| etl-refresh.yml | Least privilege: a separate release job holds contents: write, and the signing key is exposed only to the signing step. | VERIFIED |
| Build config | `build.gradle` fails closed on signing and has `verifyReleaseDartDefines` (requires a pinned key when `CURBWATCH_API` is set). CI passes `--obfuscate --split-debug-info`. | VERIFIED |
| Reproducible builds | Not achieved: unpinned transitives, no lockfile enforcement, no verification metadata, an SDK-injected wrapper. | INFERRED |
| Android Auto host validator | Non-debug builds use `hosts_allowlist_sample` (Google says to replace it with a production list). `ALLOW_ALL_HOSTS_VALIDATOR` is used only for debuggable builds. | INFERRED |

---

## 7. Play, Android Auto and CarPlay

**Manifest (VERIFIED from the release APK via aapt2).** Permissions: INTERNET, ACCESS_NETWORK_STATE, ACCESS_FINE_LOCATION, ACCESS_COARSE_LOCATION, FOREGROUND_SERVICE, FOREGROUND_SERVICE_LOCATION, FOREGROUND_SERVICE_SHORT_SERVICE (merged from WorkManager), ACCESS_WIFI_STATE, CHANGE_WIFI_STATE, NEARBY_WIFI_DEVICES (neverForLocation), BLUETOOTH (maxSdk 30), BLUETOOTH_CONNECT, ACTIVITY_RECOGNITION (plus the gms variant), POST_NOTIFICATIONS, SCHEDULE_EXACT_ALARM, RECEIVE_BOOT_COMPLETED, VIBRATE, WAKE_LOCK, CAMERA, androidx.car.app.MAP_TEMPLATES. No background location, no storage permissions, not debuggable, allowBackup=false.
Foreground service types: geolocator's service is location (0x8); WorkManager's SystemForegroundService is shortService (0x800). Exported components: MainActivity, CurbWatchCarAppService, androidx.work SystemJobService, DiagnosticsReceiver, ProfileInstallReceiver.

**16 KB page size (VERIFIED).** libsqlcipher, libmaplibre, libmlkit_google_ocr_pipeline and libdartjni are 0x4000-aligned and pass `zipalign -P 16`. libflutter.so and libapp.so are 0x10000-aligned. All arm64 libraries pass.

**Play risks.**
- Foreground-service declaration (location type) with a demo video.
- SCHEDULE_EXACT_ALARM needs a Play justification (alarm clock or calendar-like use; parking-expiry alarms are arguably acceptable but must be stated). USE_EXACT_ALARM is not requested.
- Prominent in-app disclosure before ACTIVITY_RECOGNITION, Bluetooth and location prompts.
- The Data Safety form must match the policy; fix M1 to M10 first.
- Impersonation and affiliation: NYC.gov and MTA terms bar implying a relationship. Add a disclaimer in the store listing and the About screen, and avoid city logos.
- Android Auto: the app is a POI-category Car App Library app; category approval and review via the Play Console are required.

**iOS and CarPlay.** The entitlement `com.apple.developer.carplay-parking` needs an Apple grant, which is not guaranteed. Missing `PrivacyInfo.xcprivacy` (VERIFIED) while UserDefaults is used. Info.plist usage strings are fine; `NSLocationAlwaysAndWhenInUse` is kept only for validation and should be removed unless needed. The Swift code has never been compiled (VERIFIED).

### 7.1 Draft Google Play Data Safety form

Assumptions: the plate lookup is removed (section 3, option A or B), the backend is deployed with opt-in reporting, and policy fixes M1 to M10 are made. If the lookup stays, add "Other: licence plate (shared with NYC Open Data, user-initiated)".

| Question | Draft answer |
|---|---|
| Collects or shares data? | Yes (collects optionally; shares nothing for advertising) |
| Approximate and precise location | Collected. Processed on device. Sent off device only as a block or segment id with the opt-in crowd report. Purpose: App functionality. Optional. |
| Photos | Collected on device only (encrypted vault). Not transmitted. |
| Device or other IDs | A random install ID plus a keyed IP hash sent to the CurbWatch backend only when reporting is enabled. Purpose: App functionality, Fraud prevention and security. |
| App activity (in-app actions) | Crowd reports and departure pulses (opt-in). Purpose: App functionality. |
| Diagnostics or crash logs | Local only, shared only if the user taps share. Not collected. |
| Data shared with third parties | None for advertising or analytics. Note service providers: NYC Open Data, NWS, NYC Planning Labs and OpenFreeMap receive requests and the IP (transmitted in order to serve the request). The ML Kit and Play services SDKs have their own disclosures. |
| Encrypted in transit | Yes (https) |
| Deletion request | Yes: in-app wipe clears local data; the backend ages out reports (state the retention figure). Provide a web contact or email once the placeholder is filled. |
| Data not sold | True |
| Required or optional | Optional |

---

## 8. Top-10 threat model

| # | Threat | Likelihood | Impact | Related findings | Mitigation |
|---|---|---|---|---|---|
| T1 | Plate and state leak to Socrata or a network observer via the lookup and the 12-hourly watch; breaches the owner's data rule | High (code is live) | High | F-03 | Remove or redirect (section 3) |
| T2 | Sandbox signing key reused for a store release, or the keystore leaked; an attacker ships a signed update | Medium | Critical | F-05, F-06 | Play App Signing and a separate upload key; rotate the pin; store secrets in a protected environment |
| T3 | Public repo exposes plans and the SECURITY_PLAN assumptions fail (the "private" layer, the proprietary data layer) | High (already public) | Medium | F-01 | Decide the visibility; add LICENSE; remove sensitive planning notes |
| T4 | Policy misstatements give regulatory or store-review exposure (FTC deceptive claims, Play policy) | High | Medium-High | M1 to M11 | Align policy and code before launch |
| T5 | Crowd-report poisoning from one network (3 installs = "confirmed") | Medium | Medium | F-12 | Raise the public threshold and require distinct IP prefixes and attestation |
| T6 | Departure-pulse deanonymisation (no k floor on the public pulse) | Medium | Medium-High | F-13 | k floor, rounding and noise, or make it admin-only |
| T7 | Unauthenticated DoS on `/v1/packs/download` via Range (CVE-2025-62727) | Medium once deployed | Medium | F-10 | Upgrade FastAPI, front with a CDN, strip Range |
| T8 | CI compromise steals signing passwords through a build plugin | Low-Medium | Critical | F-07, F-08 | Sign in a separate step; pin Actions by SHA; Gradle verification |
| T9 | Lock-screen or shoulder-surfing disclosure (street, summons, parked place) | Medium | Medium | F-15 | Private notification visibility; secure the map screens |
| T10 | Device seizure or malware reads plaintext native prefs (car state, Bluetooth MAC) | Low | Medium | F-14 | Move to secure storage; set the 30-minute TTL on all cached car state |

---

## 9. Findings table

| ID | Severity | file:line | Issue | Fix | Effort | Tag |
|---|---|---|---|---|---|---|
| F-01 | High | GitHub repo CosmicGrub/bronx-curbwatch | Repo is public, no licence; SECURITY_PLAN #1 fails | Decide the visibility; if it stays public, add a LICENSE and NOTICE and review the research docs | S | VERIFIED |
| F-02 | Medium | repo root | No LICENSE or NOTICE; stray opencc wheel committed (d270d6b) | Add the files (section 4.5); remove or document the wheel | S | VERIFIED |
| F-03 | High | `mobile/lib/core/sync/nyc_open_data.dart` L114-129; `plate_watch.dart`; `receipt_vault_screen.dart` ~L353-420; `automation_service.dart` L132, L225-250 | Plate lookup on banned dataset nc67-uf89; plate in URL; background repeat | Option B or A (section 3); update the policy | M | VERIFIED |
| F-04 | High | `docs/PRIVACY_POLICY.md` | Mismatches M1 to M11; unfilled placeholders | Rewrite per section 1.2 | M | VERIFIED |
| F-05 | High | `mobile/build/.../app-arm64-v8a-release.apk`; `tools/signing/release-cert.sha256` | Release APK signed with a sandbox key; the pin matches that key | Never ship it; create a new upload key offline; use Play App Signing; update the pin | M | VERIFIED |
| F-06 | Medium | `mobile/android/key.properties`; `/home/claude/keys/curbwatch.jks` | Plaintext passwords on disk (untracked, gitignored); the key was generated in the sandbox | Treat as compromised; regenerate off-box | S | VERIFIED |
| F-07 | Medium | `.github/workflows/build.yml` | Signing passwords exported via GITHUB_ENV to the whole build step | Sign in a separate step or job with apksigner; protected environment with a reviewer | M | VERIFIED |
| F-08 | Medium | `.github/workflows/build.yml` | Actions pinned by tag, not SHA; no `--enforce-lockfile`; no Gradle verification metadata; wrapper sha256 absent; unhashed pip; no Dependabot or pip-audit | Pin SHAs, add the checks | M | VERIFIED |
| F-09 | Medium | `backend/requirements*.txt` | Unpinned transitives; no hashes; `cryptography>=43,<51` | Lock with hashes (pip-compile --generate-hashes); add pip-audit to CI | S | VERIFIED |
| F-10 | Medium | fastapi 0.115.6 / starlette 0.41.3; `/v1/packs/download` | CVE-2025-62727 and others | Upgrade FastAPI and starlette; strip or limit Range; CDN | M | VERIFIED |
| F-11 | Low | `backend/api` (verify_attestation) | Placeholder attestation; HMAC token without expiry | Add Play Integrity and App Attest, or accept the risk explicitly; add token expiry | L | VERIFIED |
| F-12 | Medium | `backend/api/main.py`, `report_guard.py` | Public confirm threshold 3 reachable from one IP (3 to 5 installs per IP) | Require distinct IP-hash prefixes; raise the public threshold to 5; count by unique network | M | VERIFIED |
| F-13 | Medium | backend `GET /v1/pulse/departures`, POST route | Public, no token, no k floor | k>=5 floor, coarse buckets, or admin-only; token on POST | S | VERIFIED |
| F-14 | Medium | `auto/AutomotiveState.kt` L96-165; `BluetoothAclReceiver.kt`; `CarPlaySceneDelegate.swift` L77-105 | Car state (locations, MAC) kept indefinitely in plaintext prefs and UserDefaults | Apply TTL to all cached state; use EncryptedSharedPreferences or Keychain; exclude from backup | M | VERIFIED / INFERRED (iOS) |
| F-15 | Medium | notification channels `curb_urgent`, `curb_ongoing`; home widget | Street, summons number and parked place visible on the lock screen | Private visibility with a redacted public version; widget off by default | S | VERIFIED |
| F-16 | Low | map and nav screens | No FLAG_SECURE on the map or nav | Optional setting for FLAG_SECURE; mention it in the policy | S | VERIFIED |
| F-17 | Low | `alarm_scheduler.dart` L296/L316, `prompt_notifier.dart` L205/L230/L250, `session_controller.dart` L395, `automation_service.dart` L359 | `debugPrint` of exceptions reaches logcat in release | Route through `scrubSensitive` or guard with kDebugMode | S | VERIFIED |
| F-18 | Medium | `diagnostics/safe_error.dart` | No coordinate scrubbing despite the policy claim | Add a lat/lng regex; add a unit test | S | VERIFIED |
| F-19 | Low | `core/nav/live_feeds.dart` L63-67 | NWS-supplied forecastHourly URL fetched without host validation | Require https and host == api.weather.gov | S | VERIFIED |
| F-20 | Low | `core/sync/curbwatch_api.dart` | No https scheme check for the API base | Reject non-https unless debug | S | VERIFIED |
| F-21 | Low | `data_wipe.dart` | MapLibre ambient cache not cleared | Clear the offline and ambient cache on wipe | S | INFERRED |
| F-22 | Low | `vault/photo_vault.dart` | No AAD binding; legacy plaintext accepted | Bind the file id as AAD; finish the migration and drop legacy reads | M | VERIFIED |
| F-23 | Low | `app_settings.dart` L187 | geotagPhotos and parkRecord default ON | Default OFF or prompt at first use | S | VERIFIED |
| F-24 | Low | `data_extraction_rules.xml` | "file" domain not excluded | Exclude it (defence in depth) | S | VERIFIED |
| F-25 | Medium | iOS project | No PrivacyInfo.xcprivacy; Swift never compiled | Add the manifest (UserDefaults, file timestamp APIs as needed); compile in CI | M | VERIFIED |
| F-26 | Medium | Android manifest | Play declarations: FGS location, exact alarm, sensitive permissions; the Data Safety form | Prepare the declarations (section 7) | M | VERIFIED |
| F-27 | Low | Android Auto host validator | `hosts_allowlist_sample` in release | Replace with the production allowlist | S | INFERRED |
| F-28 | Medium | ML Kit / Play services | Telemetry unverified; the policy says "no tracking SDK" | Capture traffic on a device; reword the policy or disable the telemetry | M | INFERRED |
| F-29 | Low | `fly.toml`, `render.yaml`, `docker-compose.yml` | Placeholder `ops@example.com` contact (NWS User-Agent) | Set a real contact | S | VERIFIED |
| F-30 | Low | backend rate limits | In-memory per process; XFF trust unverified for Fly and Render | Use shared storage or an edge limiter; verify the hop count after deploy | M | INFERRED |
| F-31 | Low | backend signing | One key for manifest, overrides and delta; no domain separation | Prefix the signed payload with a type tag | S | VERIFIED |
| F-32 | Medium | NYC and MTA terms | NYC data licence unconfirmed; MTA terms apply; no affiliation disclaimer | Written confirmation; add the NOTICE (section 4.5) and a listing disclaimer | S | VERIFIED |
| F-33 | Low | `vault/photo_geotag.dart` | Stale comment about an unencrypted DB row | Update the comment | S | VERIFIED |
| F-34 | Low | `tools/audit/host_exceptions.txt` | api.weather.gov listed as backend-only, but the app calls it | Update the allowlist | S | VERIFIED |
| F-35 | Info | sqflite_sqlcipher | Licence unverified here | Check the licence file in the pub cache at build | S | INFERRED |

Effort scale: S under half a day, M one to three days, L over three days.
No SQL injection, no hard-coded secrets in the tree or in history, and no background location permission were found.

---

## 10. Gaps in this audit

- No on-device run: the SQLCipher round trip, TLS behaviour and ML Kit traffic were not exercised.
- iOS code was read only; the Swift was never compiled.
- OSV coverage of Pub and Maven is incomplete.
- The backend was never deployed, so proxy and XFF behaviour is untested.
- Terms of NYC, MTA and NWS were read from public pages (and the Masterfile); they are not legal advice.
