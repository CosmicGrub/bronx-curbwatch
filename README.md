# Bronx CurbWatch

Offline-first curb-rule engine for the Bronx. It answers one question: **can I legally park here, for this mission, with this vehicle, right now and for the next few hours?** It also covers the car dashboard (Android Auto and CarPlay), receipt and paper-sign scanning, and a parking-summons defect auditor.

## Status: read this first

Version in `mobile/pubspec.yaml` is 0.6.0+6 (git tag `v0.6.0`, local only: the push of the tag was rejected by the proxy; CI on `main` is red, see `docs/CHANGELOG.md` 0.6.0 post-ship notes). Work after the tag is committed locally as `d270d6b` ("v0.7.0 work in progress"; whether it is pushed and whether CI is green on it were not verified) and targets 0.7.0; `docs/CHANGELOG.md` has an "Unreleased 0.7.0" section. The full ledger of what is verified and what is not is `docs/MASTERFILE.md` (sections 6 and 16).

| Area | State |
|---|---|
| Backend (FastAPI, ETL, pack manifest) | <!--count:pytest-->157<!--/count--> pytest tests pass in the working tree on 2026-12-01 (70 at tag v0.6.0; the count grew with the 0.7.0 work; generated: `tools/audit/counts.sh`; `tools/verify_all.sh` fails if this drifts). The bundled pack was built from live NYC Open Data. **The backend has never been deployed**, so overrides, reports, pulse and pack updates are inactive in the app until you host it. |
| Flutter app (`mobile/lib`) | `flutter analyze` is clean and <!--count:dart-->708<!--/count--> Dart tests pass at tag v0.6.0 (the working tree has 613, of which 2 localisation tests were red mid-edit on 2026-12-01; update this number from `tools/audit/counts.sh` when the tree is green) (rule engine, parsers, auditor, discovery, automation, widget layout tests). **Nothing has been run on a device or emulator.** |
| Android native (Kotlin, Android Auto, activity receivers) | A signed 0.6.0+6 release APK built locally (pre-flight, 458 s); the same build has never gone green on GitHub CI. Nothing has run on a device. |
| iOS and CarPlay (Swift) | Never compiled. CarPlay needs Apple's parking entitlement (`com.apple.developer.carplay-parking`). |
| `mobile/assets/db/bronx_curbs_seed.db` | **Real Bronx pack** (schema v3, built 2026-12-01 from NYC Open Data): 12,104 curb segments, 49,752 parsed sign rules, plus meters, hydrants, permits, LinkNYC anchors, garages and per-street ticket statistics. About 17% of usable signs yield no rule in this pack (most are bus panels and info signs; the 2026-12-01 measurement is in `tools/gaps/GAPS.md` K1). The 0.7.0 sign classifier and 40 new reserved-space rules are in the code but this pack was NOT rebuilt, so the verdict can still miss a rule and no screen warns about unreadable signs yet. |
| Networking default | `CURBWATCH_API` is empty by default: the app is offline-first and makes no server calls unless you build with `--dart-define=CURBWATCH_API=https://...`. Closures and plate lookup go directly to NYC Open Data. |
| Statutes, fines, clocks | Unverified defaults. Not legal advice. |

Features in the working tree: verdict map with 1-tap side flip, countdown and alarms, ASP shuffle assistant, paper-sign and receipt vault, ticket defect auditor and dispute export, street closures, plate lookup, spot-likelihood estimate with map layer, destination search ranked by legality and likelihood, garage fallback with SpotHero/ParkWhiz links, opt-in motion-based "Park here?" prompts and plate watch, 311 tracker, six machine-translated languages (Spanish, Chinese Simplified/Traditional, French, Russian, Korean; English governs; not native-reviewed), Ed25519-signed pack manifests (the app verifies them only when a public key is pinned at build time; the signed overrides document is NOT verified by the app).

## Architecture

```
NYC Open Data (Socrata) ──► backend/etl/ingest_and_parse.py ──► bronx_curbs_seed.db (SQLite pack)
                                                                       │
                              backend/api (FastAPI)  ◄── manifest ┘
  /v1/status/overrides  holidays + ASP calendar + NWS alerts + Yankees lockout
  /v1/packs/*           pack manifest, download (GET /v1/curbs/delta answers 501: full packs only)
  /v1/pulse/departures  anonymous "a spot just opened" signal
                              │
                              ▼
 Flutter app (mobile/lib)
  core/engine      pure rule evaluator (no I/O, deterministic)
  core/storage     local curb DB, hardware-locked vehicle profile
  core/location    GPS + LinkNYC Wi-Fi/RTT side-of-street fusion, Bluetooth auto-pin, meter drift guard
  core/ocr         receipt / paper-sign / summons OCR (ML Kit, on device) + 7-point defect auditor
  core/session     orchestrator, discovery (destination search, likelihood), opt-in automation
  features/*       onboarding lock sheet, map, curb inspector, receipt vault, settings
                              │ MethodChannels
                              ▼
 Android: CurbWatchCarAppService (Car App Library, PARKING category)    iOS: CarPlaySceneDelegate
```

Rule precedence, highest first: No Stopping > No Standing > No Parking > Commercial Loading Only > Metered > ASP street cleaning > Unrestricted. Missions change which rules bind (for example, No Standing does not stop a quick passenger drop-off). Full details are in `docs/MASTERFILE.md`.

## Backend

```bash
cd backend
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements-dev.txt

# 1. Build the Bronx seed pack
python etl/ingest_and_parse.py --borough B --out out --manifest            # live NYC Open Data
python etl/ingest_and_parse.py --borough B --out out --manifest --fixture  # offline synthetic data

# 2. Install it into the app
cp out/bronx_curbs_seed.db ../mobile/assets/db/bronx_curbs_seed.db

# 3. Run the API
CURBWATCH_PACKS_DIR=out uvicorn api.main:app --host 0.0.0.0 --port 8000
curl localhost:8000/healthz

# Tests
python -m pytest -q tests
```

Docker: `docker compose up --build` serves the API on port 8000. Run the ETL as a one-shot job with `docker compose run --rm etl --borough B`.

Set `NWS_USER_AGENT` (the National Weather Service API requires a contact in the user agent) and optionally `NYC_ASP_FEED_URL` or an operator-maintained `data/asp_calendar.json` for ASP suspensions.

## Mobile app

The repo ships the Dart code, Android sources and manifests, and `gradle-wrapper.properties` (pins Gradle). `gradlew` and `gradle-wrapper.jar` are git-ignored on purpose; the Flutter tool regenerates them on the first `flutter build apk`. Requires Flutter >= 3.38.

```bash
cd mobile
flutter pub get
flutter analyze && flutter test
```

Release APK (no `--dart-define` means offline-first; pass your API URL to enable server features):

```bash
flutter build apk --release --split-per-abi --dart-define=CURBWATCH_API=https://your-api.example.com
```

Release signing reads `mobile/android/key.properties` (git-ignored; keep a backup of the keystore); without it the build falls back to the debug key.

The map basemap (OpenFreeMap) needs a network connection. Curb verdicts, alarms and the vault work offline.

## Testing Android Auto with the Desktop Head Unit (DHU)

1. Install **Android Auto** on the phone and the **Android Auto Desktop Head Unit** package in Android Studio's SDK Manager (SDK Tools).
2. On the phone: Android Auto settings, tap the version 10 times, then the overflow menu, **Developer settings**, enable **Unknown sources** and **Start head unit server**.
3. `adb forward tcp:5277 tcp:5277`
4. Install the debug build: `flutter run` (or `flutter install`).
5. Start the head unit: `$ANDROID_SDK_ROOT/extras/google/auto/desktop-head-unit`
6. Open the car launcher, choose **CurbWatch** (it appears under parking apps). You should see the nearby-curbs list; selecting a curb opens the action pane (**Park here**, **Route**, **Flip side**).

Car actions taken while the Flutter engine is not running are queued in SharedPreferences and drained on next launch.

## CarPlay

Requires an Apple-granted `com.apple.developer.carplay-parking` entitlement. After generating the iOS project, add `Runner/CarPlay/CarPlaySceneDelegate.swift` to the Runner target, use the provided `Info.plist` scene manifest, and test in the CarPlay simulator (I/O, External Displays, CarPlay).

## Repository layout

```
backend/   FastAPI service, ETL, tests, Docker
mobile/    Flutter app + android/ + ios/ native sources
docs/      MASTERFILE.md (start here), CHANGELOG.md, architecture diagram
tools/     release_git.sh (prepares commits, never pushes)
```

## Disclaimer

CurbWatch is a planning aid. Signs on the street always govern. The defect auditor flags potential defenses and is not legal advice. Fine amounts, clocks and thresholds in the app are configurable defaults.
