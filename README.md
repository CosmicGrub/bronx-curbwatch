# Bronx CurbWatch

Offline-first curb-rule engine for the Bronx. It answers one question: **can I legally park here, for this mission, with this vehicle, right now and for the next few hours?** It also covers the car dashboard (Android Auto and CarPlay), receipt and paper-sign scanning, and a parking-summons defect auditor.

## Status: read this first

| Area | State |
|---|---|
| Backend (FastAPI, ETL, pack manifest) | 15 pytest tests pass. Live Socrata ingestion is **untested**: the build environment had no route to NYC Open Data, so tests use the built-in synthetic fixture. |
| Flutter app (`mobile/lib`) | `flutter analyze` is clean. 56 unit tests pass (rule engine, ticket auditor, parsers, device lock, fusion math, alarm planner). UI screens have **not been run on a device**. |
| Android native (Kotlin, Android Auto) | Written but **not compiled or run**. Expect small fixes on first Gradle build. |
| iOS and CarPlay (Swift) | Written but **not compiled or run**. CarPlay needs Apple's parking entitlement (`com.apple.developer.carplay-parking`), which must be granted to your developer account. |
| `mobile/assets/db/bronx_curbs_seed.db` | **Synthetic fixture data** (28 segments). Replace it with a real ETL build before any real use. |
| Dataset IDs, sign-text patterns, statute citations, fine amounts | Defaults to verify against current NYC sources. Do not treat the app's output as legal advice. |

## Architecture

```
NYC Open Data (Socrata) ──► backend/etl/ingest_and_parse.py ──► bronx_curbs_seed.db (SQLite pack)
                                                                       │
                              backend/api (FastAPI)  ◄── manifest/delta ┘
  /v1/status/overrides  holidays + ASP calendar + NWS alerts + Yankees lockout
  /v1/packs/*           pack manifest, download, delta
  /v1/pulse/departures  anonymous "a spot just opened" signal
                              │
                              ▼
 Flutter app (mobile/lib)
  core/engine      pure rule evaluator (no I/O, deterministic)
  core/storage     local curb DB, hardware-locked vehicle profile
  core/location    GPS + LinkNYC Wi-Fi/RTT side-of-street fusion, Bluetooth auto-pin, meter drift guard
  core/ocr         receipt / paper-sign / summons OCR (ML Kit, on device) + 7-point defect auditor
  core/session     orchestrator (alarms, car UI, pulse)
  features/*       onboarding lock sheet, map, curb inspector, receipt vault
                              │ MethodChannels
                              ▼
 Android: CurbWatchCarAppService (Car App Library, PARKING category)    iOS: CarPlaySceneDelegate
```

Rule precedence, highest first: No Stopping > No Standing > No Parking > Commercial Loading Only > Metered > ASP street cleaning > Unrestricted. Missions change which rules bind (for example, No Standing does not stop a quick passenger drop-off). Full details are in `docs/MASTERFILE.md`.

## Backend

```bash
cd backend
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt

# 1. Build the Bronx seed pack
python etl/ingest_and_parse.py --borough B --out out --manifest            # live NYC Open Data
python etl/ingest_and_parse.py --borough B --out out --manifest --fixture  # offline synthetic data

# 2. Install it into the app
cp out/bronx_curbs_seed.db ../mobile/assets/db/bronx_curbs_seed.db

# 3. Run the API
CURBWATCH_PACKS_DIR=out uvicorn api.main:app --host 0.0.0.0 --port 8000
curl localhost:8000/healthz

# Tests
python -m pytest -q
```

Docker: `docker compose up --build` serves the API on port 8000. Run the ETL as a one-shot job with `docker compose run --rm etl --borough B`.

Set `NWS_USER_AGENT` (the National Weather Service API requires a contact in the user agent) and optionally `NYC_ASP_FEED_URL` or an operator-maintained `data/asp_calendar.json` for ASP suspensions.

## Mobile app

One-time project generation (this repo ships the Dart code, native sources and manifests, but not the generated Gradle wrapper jar, mipmaps or Xcode project):

```bash
cd mobile
flutter create --platforms=android,ios --org com.bronxcurbwatch --project-name bronx_curbwatch .
git checkout -- android ios lib pubspec.yaml   # keep this repo's versions of the files flutter create overwrote
flutter pub get
flutter analyze && flutter test
```

Release APK (point `--dart-define` at your deployed API; the default is the Android emulator's host alias):

```bash
flutter build apk --release --dart-define=CURBWATCH_API=https://your-api.example.com
```

Release signing reads `mobile/android/key.properties`; without it the build falls back to the debug key.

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
docs/      MASTERFILE.md, CHANGELOG.md, architecture diagram
```

## Disclaimer

CurbWatch is a planning aid. Signs on the street always govern. The defect auditor flags potential defenses and is not legal advice. Fine amounts, clocks and thresholds in the app are configurable defaults.
