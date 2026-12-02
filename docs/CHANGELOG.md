# Bronx CurbWatch: Changelog (canonical)

Amend in place; newest first. Each entry maps to a node in `curbwatch-architecture.svg` (tag in brackets).

## 0.11.0 · 2026-12-01 · Transit pack, honest zones and bus lanes (builds on `3a4abb5`)
Implements Masterfile 27.3 items A-C in their foreground, offline form. Transit is information only: it never changes a parking verdict. No device test; unit tests only.

### Added
- [DATA] **Standalone transit pack** `mobile/assets/db/bronx_transit.db` (1.04 MB, rev `1-live-bronx-transit-2026-12-01`), built by `backend/etl/build_transit_pack.py` (30 tests) from MTA GTFS and data.ny.gov and NYC Open Data: 135 stations (112 subway, 23 Metro-North), 441 entrances, 567 line shapes, 3,272 bus stops, 644 bus lanes, 41 camera (ACE) routes. Separate from the curb seed DB so it cannot alter a verdict. Box lat 40.78..40.92, lng -73.94..-73.74 (padded for stations/stops).
- [MAP] **Transit layers** (`core/transit/*`, `features/map/experience/transit_*.dart`): subway, Metro-North and bus lines (own colour set, no MTA bullets or map), named stations, bus stops from zoom 15.5, rebuilt on every style load, separate from the curb dots.
- [MAP] **Transit here notes** (`TransitNotesView`, `SessionController.transitNotesFor`) on the parked card and curb sheet: nearest entry entrance and walking minutes (straight line), bus stop within 25 m (No Standing; length is on the sign), bus lane within 20 m, camera route status.
- [MAP] **Zone tap sheet and map key**: tap a zone for what it means; a key lists the colours in use. Stadium red, industrial teal (was blue), bus lanes orange dashed.
- [SETTINGS] `transitRadius` (400/600/800/1200 m, Settings > Parking).

### Changed
- [MAP] Buttons renamed "Zones and bus lanes" and "Transit lines and stops" (all 7 languages, guide text, settings text). Transit radius default 600 m (was a fixed 800 m).
- [UI] `transitOnly` now uses the setting instead of the 800 m constant.

### Fixed during audit (Team H)
- Tapping a zone: zones are fill annotations whose taps do not reach the map-click handler, so `onFillTapped` is now registered and mapped to the zone (one sheet at a time). Transit layer updates are serialised, and a rebuilt pack of the same size now replaces the copy on disk.
- Accepted: bus-lane proximity uses the lane's vertices within 20 m, so a long sparse lane can be missed (notes are informational).

### Known limits (honest)
- Camera status is derived at run time from the published implementation date (the dataset has no fines date), assuming fines from date + 60 days, so a shipped pack does not go stale. This conflicted with the MTA page read on 2026-12-01 (Bx21 showed warning; the pack says fining), so the app words it as "fines likely but not confirmed". Verify before relying on it.
- Zone outlines are still the hand-drawn approximate shapes; official IBZ boundaries not found/loaded. Not built: live alerts, events/film overlays, park-here-ride-there, offline stadium schedule, line-layer taps.
- Metro-North ADA unknown. Not real time. Label font `Noto Sans Regular` untested on device. MTA terms on bundling simplified shapes unconfirmed: email opendata@mtahq.org.
- Files touched were run through `dart format` this build, so the diff for session_controller, app_settings, settings_registry, bronx_map_screen, curb_inspector_sheet and map_guide includes formatting changes.

### NOT in 0.11.0: Pinpoint me (merged into `main` after the 0.11.0 build; ships in the next build; no device test)
#### Added
- [LOCATION] **Pinpoint engine** (`core/location/pinpoint_engine.dart`, 10 unit tests): samples GPS until the fix is within 8 m or 8 s pass, weights tight readings over loose ones, labels quality (exact, good, rough, poor, stale), and never presents an old cached position as live.
- [MAP] **Locate button upgraded** (`SessionController.pinpoint`, `bronx_map_screen.dart`): shows "Finding your exact position…", then flies the camera to you from any distance at a zoom matched to the accuracy, and states the accuracy in plain words (ft and m). Plain failure messages for location off, permission denied, permission blocked and no fix. Long-press the button to follow your position until you drag the map.
#### Known limits (honest)
- New messages are English only for now (the other 6 languages still need translating). No accuracy ring is drawn yet (the phone's own location dot is used). The web preview map has not been given the button. Not tested on a phone.

### NOT in 0.11.0: Citywide driving navigation (merged locally; unreleased; simulated tests only, never run on a phone or in a car)
#### Added
- [NAV] **Citywide road graph** (`core/nav/road_graph.dart`, asset `assets/nav/nyc_roads.cwg`, 9.6 MB, built by `tools/nav/build_road_graph.py` from the city street centreline file): all five boroughs, 107,675 street segments, one-way aware (direction rule verified on the data), bridges and tunnels connect the boroughs.
- [NAV] **Router, turn-by-turn, search and guidance** (`router.dart`, `maneuvers.dart`, `geocoder.dart`, `nav_session.dart`): turn costs, no illegal U-turns, named spoken steps, offline address/street/intersection search with a borough, off-route detection and reroute, arrival. **Drive screen** (`features/nav/`) and a Drive button on the map.
- [NAV] **On foot or on wheels** (`core/session/experience_mode.dart`): with a car connected the app drops walking wording; 10 s grace after disconnect.
- [NAV] **Rush hour, weather, closures, snow priority** (`conditions.dart`, `live_feeds.dart`, `assets/nav/speed_profile.json`): hour-of-week congestion from about 755,000 DOT speed readings, today's construction closures matched by position and street name, National Weather Service class by a fixed borough point (your position is never sent), plow-priority streets in snow.
- [NAV] **Tolls** (`tolls.dart`, `assets/nav/tolls.json`): car prices for 9 MTA crossings and the Manhattan congestion toll (peak/overnight, E-ZPass or by mail, once-a-day, tunnel credit), charged on entry. Routing choices Fastest / Balanced / Avoid tolls and E-ZPass or not, remembered on the phone. The preview card lists each toll, offers a cheaper route with the extra minutes, and shows the rate date.
#### Known limits (honest)
- Nothing is device-tested; the screens have no widget tests. No turn restrictions, lanes or signals (not in any free city file). Traffic factors come from arterial sensors (thin in the Bronx). Weather multipliers and the snow-plow letters are assumptions. Addresses are interpolated. Navigation text and voice are English only.
- Tolls: rates were read from agency pages on 2026-12-02 (Port Authority rates only from secondary sources, listed for information, not routed). The collection direction is verified only for the Verrazzano (toward Staten Island); the other crossings are assumed tolled both ways. The congestion line is fitted to 60th Street. Time of entry is taken as the departure time.

## 0.10.0 · 2026-12-01 · Guide me to the car, Car not there?, garage level (builds on `efb286b`)
Implements the foreground-safe part of Masterfile 26.1 (items 5 compass arrow with haptics/voice, 10 car-missing flow, 8 garage level, 11 screen-reader announcements, 4 honest accuracy, 16 leave-by text). No device test; unit tests only. Everything needing background location, a new data pipeline or a hosted service is NOT built (see Masterfile 26.2).

### Added
- [MAP] **Guide me to the car** (`features/map/find_car_screen.dart`, `core/location/find_car.dart`): arrow rotated by the turn from the smoothed course over ground to the bearing of the car, distance, plain-words direction, walking minutes, accuracy wording (good/rough/poor). Position stream only while the screen is open and the app is resumed; subscription and pulses are cancelled when backgrounded. Never prompts for permission. With no walking direction yet it shows the compass letter and says so instead of guessing.
- [MAP] **Pulses and voice**: `ProximityBand` far/near/close/arrived sets the haptic cadence (needs the existing Haptic feedback setting); `AnnounceGate` limits speech and screen-reader announcements to band changes or 25% and 15 m moves, at most every 8 s; new setting `findCarVoice` (default OFF, Settings > Accessibility). A live region carries the sentence for TalkBack/VoiceOver.
- [MAP] **Car not there?** (`features/map/car_missing_screen.dart`, `core/location/tow_pound.dart`): Bronx tow pound address/hours/closures/what to bring and plain notes, copied from nyc.gov and 311 on 2026-12-01 and dated on screen, with links to the city lookup. Plate never entered or sent by the app. Reachable from the parked card even when you are at the spot.
- [VAULT] **Garage level from the spot photo** (`GarageNote.parse`, `_readGarage`): on-device text recognition on the photo before it is encrypted into the vault; only a short label such as "Level 3, Row C" is stored (`garage` in the spot entry); 8 s limit; shown on the guide screen and confirmed in a snackbar.
- [MAP] **Leave-by line**: when a move-by time exists, "Be back by X: leave by Y" = walking time + 5 min.
### Changed
- Guide text for Photo of my spot no longer says no text is read; the Walk back entry explains Guide me and Car not there?.
- `tools/audit/host_exceptions.txt`: map hand-off links documented (efb286b).
### Not built
- Leave-place notification, last-driving-fix and Bluetooth-disconnect pins (background location), offline pedestrian routing, step-free routing, watch glance, extra layers and boroughs. A walk-time-aware alarm is text-only for now.

## 0.9.3 · 2026-12-01 · Walk back to the car, parking record, auto side-of-street (builds on `2182a95`)
Implements the first four items of the Masterfile 26 recommendation (1, 2, 4, 16) plus travel modes. No device test; unit tests only.

### Added
- [MAP] **Walk back to the car** (`core/location/walk_back.dart`, `_CarDistance` on the parked card): distance, compass direction and walking minutes (from the Walking-speed setting), refreshed by a quiet position read every 30 s only while the parked card is on screen and the map page is visible (skipped when another page covers it or the app is in the background). **Walk there** opens turn-by-turn walking directions in the maps app (Apple Maps on iPhone, Google Maps link otherwise); a menu adds Transit, Bike and Drive (`TravelMode`; Apple Maps has no bike flag, so Bike opens walking there). The link contains only the destination. CurbWatch draws distance and direction, not turn-by-turn: there is no routing service, by design, so no location goes to a third party except the maps app the person opens.
- [SESSION] **Parking record** (`core/vault/park_record.dart`, `VaultKind.parkRecord`, setting `parkRecord`, default ON, Settings > Privacy): at park time the vault stores street, side, verdict, headline, governing rule, up to 6 findings, location accuracy, fix method, whether the fix was ambiguous, how the side was chosen, and the data revision (`seed_rev`). The plate is never copied. A Flip updates the same record. Shown in Vault > My spots (tap for detail).
- [SESSION] **Auto side-of-street** (`core/location/side_inference.dart`, `travel_heading.dart`, setting `autoSide`, default ON, Settings > Parking): only when the fix is ambiguous (two opposite curbs equally likely) AND a fresh driving heading exists (last known position, under 90 s old, speed at least 2 m/s) AND the heading is within 30 degrees of the street axis, the curb on the right of travel is chosen and the app says so; Flip is one tap. Otherwise behaviour is unchanged.
- [MAP] After an **automatic** park (Bluetooth, car or motion), a one-time "Add photo" prompt if the session started in the last 30 minutes.
- [ONBOARDING] Guide entry `walkback` (18 controls); guide test requires its icon.
- [TEST] `test/geotag_features_test.dart` (side inference geometry, heading acceptance, walk-back maths, directions links per mode and platform, park record, settings defaults/reset).

### Not done / honest limits
- Not verified on a device: heading from the last known position depends on the phone having had recent location updates while driving; if not, side inference simply does not run. On one-way streets where left parking is legal the guess can be wrong (it says so and Flip fixes it).
- No in-app turn-by-turn (no routing service). Directions need the maps app; offline behaviour is that app's.
- No "your car is N minutes away" notification when leaving a place (Masterfile 26 item 1, second half): needs geofencing and a background-location decision.
- Evidence items still to do: ticket-to-session match (26.5) and a dispute packet that includes the record (26.6).

## 0.9.2 · 2026-12-01 · Photo of my spot (builds on `2a4d65a`)
No device test; unit tests only.

### Added
- [VAULT] New vault kind `VaultKind.spotPhoto` and `core/vault/spot_photo.dart` (`SpotPhotos`): a camera photo of where the car is, linked to the current parking session by `data['sessionId']`. No OCR (there is nothing to read, which is why the scanner could not be used). Same encrypted photo store, export and delete behaviour as other vault photos. A retake replaces the earlier photo for the same session; the picker's cache copy is always removed.
- [MAP] Parked card: **Photo of my spot** chip (becomes **Retake photo**), a 56 dp thumbnail that opens a larger view, and an **Add photo** action on the "Parked" message right after I parked here. Re-parking is a new session and starts without a photo.
- [VAULT] New tab **My spots** in the vault lists every spot photo with its geotag label (when `geotagPhotos` is on, default ON).
- [ONBOARDING] Guide entry `spotphoto` (17 controls now); the guide test also requires the new icon.

### Changed
- [VAULT] The no-prompt location helper moved from the vault screen to `core/vault/photo_fix.dart` (`photoFix`) so both capture paths share it; behaviour unchanged.

### Not done / honest limits
- Not verified on a device (camera permission flow, thumbnail decryption, geotag on a real phone).
- The photo is NOT shown automatically when the session ends or on a later visit: it is tied to the current session and listed in the vault. A "where did I park" reminder that shows it after the app is reopened is not built.
- Showing a photo's place on the map, EXIF handling, and contributing photos to a shared database remain as in Masterfile 25.1 (shared contribution still needs an explicit per-photo opt-in decision and a hosted server).

## 0.9.1 · 2026-12-01 · Button tour (first-run onboarding) and map blink fix (builds on `78836a3`)
No device test; unit and widget tests only.

### Added
- [ONBOARDING] `features/onboarding/map_guide.dart`: a paged tour shown once on first launch (before the vehicle-lock sheet and What's new). It has a welcome page, one page per control (16 entries in `kGuideItems`: curb dots, vehicle bar, vault, settings, mission chips, search, likelihood chip, zones, transit, locate, day/night, map view, nearby list, I parked here, session card, demo banner) and a cheat sheet. Each page shows a small diagram of the map screen with the control highlighted, where it is, what it does, and what you will see. The first-run flag `guide_seen` is stored up front so the tour never traps anyone. Re-open: **Settings > Map and display > How the buttons work** (`help.guide`).
- [TEST] `test/map_guide_test.dart`: fails if a button icon on the map screen has no guide entry, checks entries are complete and unique, walks the whole tour, and checks a 320 dp-wide phone has no overflow.

### Fixed
- [MAP] Tapping map buttons made the map blink and, for several buttons, nothing seemed to change. Cause: every redraw cleared all dots, kerb lines and overlays, then re-added them over several asynchronous platform calls. Now `DrawSignature` skips a redraw whose result would be identical, and a real change adds the new drawing first and removes the old one afterwards (no empty frame). Tests: `test/draw_signature_test.dart`.

### Improved
- [MAP] Zones, Transit only and Day/night show a short message saying what happened (Zones says so when there is nothing to outline here; Transit only says how many curbs remain).

### Not done / honest limits
- Not verified on a device. The blink fix is reasoned from the code, not measured; if a button still does nothing on a phone, that needs a screen recording or the on-screen text.
- The guide is English only (English is authoritative). Map view and Day/night tooltips are still English-only strings.
- Team H audit of this version: see BOARD.

## 0.9.0 · 2026-12-01 · Photo geotags (builds on `3429293`)
No device test; unit tests only.

### Added
- [VAULT] Each photo taken with the **camera** in the vault records where it was taken: `PhotoGeotag` (`core/vault/photo_geotag.dart`), stored inside the entry's own `data['geo']` (lat, lng, accuracy, time, and, when the fix is accurate enough and not ambiguous, the curb block id and street name). No schema change. Rules: a fix worse than 150 m is not stored; the street name needs 50 m or better and the curb block 25 m or better (opposite curbs in the Bronx can be closer than 50 m); the app never shows a location permission prompt during a scan (no permission, no tag); a last-known position is used only if under 30 s old; the whole fix is capped at 6 s and never blocks saving beyond that; gallery photos are never tagged (they were not taken here and now). A paper-sign photo is filed under the geotag's block when there is one (previously: the session block or the first nearby block). Vault cards show "Taken near <street>" (or rounded coordinates, marked rough above 60 m).
- [SETTINGS] `geotagPhotos` (**Settings > Privacy > Remember where photos were taken**, default ON, reset with the Privacy section). The tag stays on the phone (the vault database row is not encrypted; only the photo file is): it is in the data export and erased by delete-all, and no code path sends it anywhere. 11 tests (`photo_geotag_test.dart`).

### Not done (decisions)
- Contributing photos or places to a shared database is NOT built. It would be a new personal-data flow (location plus an image of a sign); it needs a per-photo opt-in, the block id only (never raw coordinates or the image), a server to receive it, and Play Data Safety changes. Scoped in Masterfile 25.
- A dedicated "photo of my parking spot" capture (no text to read) is not built: the vault scanner rejects photos with no readable text.
- EXIF: photos are saved as the picker returns them; whether the camera embeds its own GPS EXIF in the file, and whether the export zip therefore carries it, is NOT verified on a device.

## 0.8.1 · 2026-12-01 · Departure ping and report lookups are now opt-in (builds on `7271a92`)
Closes L49 (found by Team H in the 0.8.0 audit). No device test; unit tests only.

### Changed
- [PRIVACY] New setting `shareDepartures` (**Settings > Privacy > Help other drivers (share departures)**, default OFF, stored in `AppSettings`, reset with the Privacy section). When OFF the app sends no departure ping when a session ends (`SessionController._endSessionLocked`) and makes no `GET /v1/reports?segment_id=` request when a block is inspected (`communityReports` returns an empty list). When ON both happen, as before. User-initiated wrong-verdict reports are unchanged. No effect on current builds, which have no server configured. 3 tests (`xb_automation_native_test.dart`).
- [TEST] `speed_feed_test.dart` hard-coded 12:00Z as "now" while the service reads the real clock, so four tests failed once the real time passed 13:00Z on 2026-12-01 (found when re-running the suite later the same day; a latent time bomb in the 0.8.0 gate). The test now uses the real clock.
- [DOCS] `docs/PRIVACY_POLICY.md`: the server row and bracketed owner note now describe the opt-in; Masterfile contract #5 and L49 closed.

## 0.8.0 · 2026-12-01 · Day and night mode, kerb lines (beta), tilt views, checked overrides, go-live tooling (builds on `902a4e2`)
**Nothing in this section has run on a device or emulator.** "Tests" means unit and widget tests on a development machine. This build adds the first runtime map layers and the first app-side check of signed server documents; both are inert until their prerequisites exist (a data pack with street directions; a pinned public key plus a deployed server).

### Added
- [THEME] Day and night mode (`AppThemeMode.auto`, Settings > Theme): light from sunrise to sunset, dark otherwise, computed on the phone from the date and the Bronx's position (`core/theme/sun.dart`, no network, no location permission). A timer re-evaluates at the next sunrise or sunset and on app resume; the map switches between OpenFreeMap `liberty` (day) and `dark` (night) styles and redraws; kerb-line casing turns light at night; a map button cycles Day and night, Light, Dark. Default stays Dark (unchanged). 7 tests (`test/theme/day_night_test.dart`). Not verified: Android Auto and the home-screen widget keep their own colours; system status-bar icon contrast on the light theme; the OpenFreeMap dark style on a real device.
- [MAP] Team M, M0 + M1 (beta, setting **Settings > Map > Kerb lines (beta)**, default OFF): the map adds a GeoJSON source and layers on top of the OpenFreeMap style: a dark casing line and a verdict-coloured line along each block, and a pulsing halo around the parked car (`features/map/experience/kerb_renderer.dart`, `kerb_layers.dart`). Dots stay drawn and remain the tap targets and the tested fallback. Any plugin error is logged (`CrashLog`) and disables the layers for that style load instead of repeating. The pulse is capped at 24 fps, runs for 6 s after a redraw or camera move, stops when the app leaves the foreground, and is a still ring under Reduce motion or the OS "remove animations" flag. Layers are re-created on every style load. Tests: `kerb_layers_test.dart` (GeoJSON order and properties, skipped rows, model fields, halo bounds).
- [MAP] A map-view button cycles Flat, Tilt (45 deg) and Drive (58 deg pitch). **Drive does not yet rotate to your heading**: the heading input is not wired, so it keeps the current map bearing (stated, not a bug). Duration 0 under Reduce motion.
- [ETL, additive] `curb_segments.axis_deg` (nullable): the direction of the street (0..180, no travel sense) from the two sign positions furthest apart on a block face, stored only when they are at least 60 ft apart (`street_axis_deg`, `MIN_AXIS_SPAN_FT`). Schema version stays 3 (older apps ignore the column; newer apps treat a missing column as null). 6 tests (`test_street_axis.py`).
- [SYNC] Team G/E, app-side check of signed server documents (`core/sync/freshness_guard.dart`, wired into `fetchOverridesJson` and `fetchManifest`): when a public key is pinned at build time the app now requires a valid Ed25519 signature, a `valid_until` not past (10 minutes of clock allowance), and a `serial` not lower than the highest already accepted for that document (kept in SharedPreferences, separate floors for overrides and manifest; the floor moves only after every check passes). A rejected overrides document makes the app fall back to the statutory holiday calendar and say "Live overrides could not be verified". With no key pinned (every build so far) nothing is checked, as before. Mirrors the backend `verify_document`. 13 tests; the cross-language fixture gained a `manifest_with_freshness` vector signed by the real Python signer. **A manifest without `serial`/`valid_until` is now rejected when a key is pinned** (the server always stamps both).
- [OPS] `tools/ops/smoke_check.py` (+ 8 tests): synthetic check of a deployed API: `/healthz`, `/readyz`, signed + unexpired + non-rolled-back overrides and manifest (same three checks as the phone, state file for the serial floor), Bronx pack listed. Exit 0/1, no user data.
- [DOCS] `docs/PRIVACY_POLICY.md` (draft for owner review, facts read from the code), Masterfile sections 23.7 and 24 (go-live plan, researched 2026-12-01), 25 (what to do next).

### Changed
- `curbLine` default offset is now 0 (the segment point is already on the kerb side); `CurbSegment` gains `axisDeg`. **Finding:** the pack's `bearing_deg` is the bearing from a curb to the OPPOSITE curb (across the street, from the ETL's `bearing_deg(seg, opposite)`), it is NULL for 8,438 of 12,104 Bronx segments and meaningless where the two points coincide, so it cannot be used as a street direction. The kerb lines therefore read `axis_deg` only. The scaffold's assumption (v0.7.0 notes) was wrong and is corrected here.
- Version 0.8.0+8 (pubspec, `kAppVersionName`, What's new entry, Masterfile header).

### Not verified / still open
- The bundled seed DB still has no `axis_deg` unless the data rebuild below is recorded as done: with the current pack the kerb-line layer draws nothing (every segment is skipped) and only the car halo shows. See Masterfile section 24.2 for the data-rebuild status in this build.
- Whether runtime layers on top of the OpenFreeMap `liberty` style count as a "customised style" (which OpenFreeMap says must be self-hosted) is unconfirmed; ask info@openfreemap.org before widening the default (Masterfile section 23.3 item 5).
- Kerb lines, pulse, tilt views and the freshness check have never run on a device. Frame time and battery are unmeasured.

## 0.7.0 · 2026-12-01 · Languages, What's new, resilience, signed overrides, CI gates (HEAD `d270d6b` plus the X-ops and X-app audit fixes below)
Format as above. **Shipped 2026-12-01 as 0.7.0+7 at `902a4e2`; nothing in this section has run on a device or emulator.** "Tests" means unit and widget tests on a development machine.

### Added
- [I18N] Team L: six machine-translated languages ship in the working tree: Spanish (`es`), Simplified Chinese (`zh`), Traditional Chinese (`zh-Hant`), French (`fr`), Russian (`ru`), Korean (`ko`); 308 ARB keys per language (`mobile/lib/l10n/app_*.arb`), a Language entry in Settings (`language_picker.dart`), `resourceConfigurations` and `res/values-*/strings.xml` for the launcher label and widget description only, `locales_config.xml`. **Machine translation by Claude, no native-speaker review (`tools/i18n/REVIEW_STATUS.csv` = `machine`); English is authoritative and governs rules, tickets and exports (the picker says so).** English stays the default (`langOverride` empty; "device language" is opt-in). Not translated: about 880 of 1,158 inventoried UI strings (most settings titles and descriptions, vault body text, onboarding, discovery panel, automation notification text beyond the alarm/prompt keys, TTS text, Kotlin/Android Auto text, the dispute PDF/CSV export on purpose). Data text (street names, sign text, violation descriptions) is never translated. Not shipped: Arabic, Urdu, Yiddish (RTL layouts unconverted), Polish, Italian, Bengali, Haitian Creole. Gates: `check_arb.py` (key parity, ICU, placeholders, plural categories, shipped tags equal ARB files, REVIEW_STATUS rows). Contract: engine text now comes from `CurbL10n.t`, so `rule_evaluator.dart` imports `core/l10n/curb_l10n.dart` (documented exception in `tools/audit/engine_import_exceptions.txt`; a test asserts identical verdicts in every shipped language; the purity decision is still open).
- [GAPS] Team K, sign parser classes: `backend/etl/sign_classes.py` classifies every NYC sign text as `rule`, `informational`, `other_vehicle` (shared e-scooter), `covered_by_engine` (overnight truck ban), `parking_orientation` or `verify_on_sign`; anything not matched by an explicit pattern is `verify_on_sign`, never informational. The parser gained reserved-space rules (NYS road test, ambulette/Access-A-Ride, NYP press plates, year-round farmers market: +40 rules in code); seasonal farmers-market signs stay unparsed and flagged. `notice_for()` produces a user text for orientation, verify and seasonal-year-round signs. Measured on a fresh Bronx dump (`tools/gaps/GAPS.md` K1): 59,861 usable signs, 469 `verify_on_sign` (387 "DESCRIPTION NOT AVAILABLE"). **The bundled seed pack was NOT rebuilt, no `sign_notices` table exists and no screen shows these notices yet (K3, K5): users see none of this until an ETL run, a `bundledSeedRevision` bump and a UI line.** 104 real sign texts pin the classes (`backend/tests/real_sign_texts.json`).
- [WIDGET] Team K (uncompiled by Gradle, K7): the widget and car deadline is the EARLIER of paid-until and move-by (`sessionDeadline`; a meter paid to 6 PM no longer hides a 4 PM No Standing); after expiry the widget says "Move now" (`WidgetModel.kt`) and an inexact alarm redraws at the deadline instead of a negative chronometer. Tests: `widget_bridge_test.dart`, `tools/gaps/check_widget_model.sh` (JVM checks of the model). `CurbWidgetProvider.kt` itself has not been compiled by Gradle; no launcher has shown it.
- [STORAGE] Teams D/G: `PackInstaller` (`core/storage/pack_installer.dart`): a downloaded pack is checked first (integrity, schema version 3, required tables, minimum segment count, at least half the current segments), installed through a temp file and rename, the previous pack is kept as `<live>.bak` and restored if the new one cannot be opened; `LocalCurbDb.installPack` rewritten on it (`pack_installer_test.dart`, fakes only).
- [HARDENING] Teams D/G: one response check for every API call (`curbwatch_api.dart`: 429 with `Retry-After`, per-endpoint blocked-until, optional persisted daily cap `DailyCapStore`/`PrefsDailyCapStore`); `CrashLog` serialised append queue with size rotation (`crash_log_test.dart`).
- [SETTINGS] Teams D/G: "quiet hours also silence Park here? prompts" is an opt-in setting (`quietAppliesToPrompts`, default off = unchanged behaviour; `QuietAwarePromptNotifier`, `quiet_prompt_notifier_test.dart`). Urgent alarms are never quieted unless their own switch is on. Known: a deferred non-urgent alarm can still land after the move-by time (H finding, not fixed).
- [API] Team E, signed overrides: `GET /v1/status/overrides` carries `serial` (epoch seconds) and `valid_until` (never past the end of the NYC calendar day) and, when `CURBWATCH_MANIFEST_SIGNING_KEY` is set, the same Ed25519 signature as the manifest; `verify_document` and `python -m api.manifest_signing verify --require-fresh/--min-serial/--state` reject bad signatures, expired and rolled-back documents. Without a key the document is served unsigned (serial and valid_until are then informational only). **The mobile app does not verify the overrides signature, `valid_until` or `serial` (only the pack manifest is verified, and only when a public key is pinned at build time).** The cross-language fixture `mobile/test/fixtures/manifest_vectors.json` gained an `overrides_with_freshness` vector (additive; Dart and Python canonical bytes agree for all four vectors).
- [API] Team E: `GET /v1/curbs/delta` now answers an honest `501` ("full pack only"; the pack carries no per-row change data); `GET /readyz` is read-only (no SQLite write lock), cached 5 s and rate limited (bucket `ready`, 60/min per client); per-IP daily cap on `POST /v1/reports` (default 100, memory only); IPv6 clients keyed by /64; multiple `X-Forwarded-For` lines handled; `/metrics` counts rate-limited `ready` requests.
- [ETL] Team E: `Fetcher.fetch` raises `TruncatedFetchError` instead of returning a prefix at `max_rows`; `add_ticket_risk.py` derives the fiscal-year dataset and window from the date (`ticket_sources.json`), refuses unknown/stale datasets, thin data, low street-match rate or truncated aggregates (exit 1, pack untouched; `--allow-thin` is for local experiments only); `verify_pack.py` checks integrity, schema range, borough, built-at (future/rollback), recorded `rows_*` counts, orphan rules and the manifest entry; `sync_asp_calendar.py` warns when the new calendar has under 90 days left; the API warns at startup when the operator ASP calendar is short.
- [CI] Teams F/H: `gates` job runs `tools/verify_all.sh --ci` (history secret scan, PDF content check, version agreement, count gate, engine purity, iOS target) and `android-apk` needs it; Flutter pinned to 3.50.1 (gate compares it with the local SDK); pub and Gradle caches; `ios-build` is non-blocking; top-level `permissions: contents: read`; secrets go through `env:` only and pull requests never receive them.
- [IOS] `mobile/ios/Podfile` (`platform :ios, '15.5'`) and deployment target 15.5 for `google_mlkit_commons`. Never run on a Mac; CarPlay Swift never compiled.
- [RELEASE] Team R: `tools/release/build_release.sh`, `package.sh`, `verify_build.sh`, `apk_inspect.py`, `negative_signing_test.sh`: one command builds the three split APKs from the pubspec version, refuses to overwrite a released folder, deletes stale APKs and the old R8 mapping before building, verifies signature, pinned certificate, versionName/versionCode (build + 1000/2000/4000), permissions diff, 16 KB alignment and the seed DB, packages the mapping, a `git archive` zip (secret-scanned) and a verified bundle, and writes `BUILD_REPORT-<ver>.md/.pdf`. `tools/release_git.sh` groups commits by area. Pre-flight of 0.6.0+6 built in 458 s; the 0.7.0 tree has not been built.
- [DOCS] `tools/audit/counts.sh`, `tools/audit/build_docs_pdf.sh` (PDF carries a `src:` stamp of the `.md`), `tools/gaps/GAPS.md`.
- [MAP, not wired] `mobile/lib/features/map/experience/` (`curb_line_geometry.dart`, `map_camera_presets.dart`, `map_motion_spec.dart`) and 8 tests: scaffold only, no screen uses it, never seen on a phone. Roadmap: Masterfile section 23.

### Changed
- `rule_evaluator.dart`, models, theme and several screens read text through `CurbL10n` (English output byte-identical).
- Overrides responses are cached per NYC calendar date (see Fixed).
- `/v1/packs/download/{boro}` 404 no longer echoes the requested borough text.
- `build.yml` also runs for pushed `v*` tags (before, the docs said tags were built but only `main` was).

### Fixed (X-ops audit, 2026-12-01, with tests)
- [API] A cached overrides document was served for up to 5 minutes after NYC midnight, describing yesterday's ASP status with a signature the clients' 10-minute skew allowance would still accept. The cache key now includes the NYC date; expired cache entries are dropped (`test_overrides_cache_does_not_cross_nyc_midnight`).
- [ETL] `sign_classes.classify_sign`: unanchored informational patterns (PANEL, DELINEATOR, O'CLOCK ARROW) could hide a regulatory text the parser did not turn into a rule (for example "HANDICAPPED PARKING ONLY YELLOW DELINEATOR" was `informational`). Regulatory vocabulary now forces `verify_on_sign`; all 104 real texts keep their class.
- [CI] `build.yml`: the keystore passwords are masked before they are exported to later steps (they were masked after); tag pushes now trigger the workflow as documented.
- [API] `curbwatch_rate_limited_total` never listed the `ready` bucket; unknown-borough error echoed user input.

### Security
- Secrets scan of the working tree and all history (X-ops): no keystore, `key.properties` or password was ever committed; the one local `key.properties` is git-ignored and outside history; the only PEM-looking text is an intentionally invalid fixture in `test_manifest_signing.py`.
- Signed overrides protect nothing until the owner generates a signing key, sets `CURBWATCH_MANIFEST_SIGNING_KEY` on a hosted backend and pins `CURBWATCH_MANIFEST_PUBKEY` at build time, and until the app learns to verify the overrides document (not built).

### Added (late in 0.7.0)
- [WHATS-NEW] Standing rule (owner, 2026-12-01): every build ships an in-app "What's new" explaining the differences between versions. `core/release/release_notes.dart` holds one plain-language entry per build (0.3.0 to 0.7.0 backfilled), `features/settings/whats_new_screen.dart` shows it (Settings > About > What's new) and a one-time dialog after an update (`WhatsNewStore`, shown after the profile-lock sheet). `test/release_notes_test.dart` fails the build if the pubspec version has no newest entry or the entry is missing from this changelog; `tools/verify_all.sh` repeats the check.
- [AUDIT] Team X-app fixed four defects with regression tests: PackInstaller kept the live pack when the first rename failed (it used to delete it and fall back to the bundled seed); sqflite `args [...]` text could carry a plate or coordinates into the shareable log (now redacted); Spanish "curb is closed" read as "sidewalk is closed" (corrected); the "English governs" note is now part of the TalkBack label. `CurbWidgetProvider.kt`, `WidgetModel.kt` and `ActivityTransitionReceiver.kt` compile (`compileDebugKotlin` succeeded in a background run).

### Not verified
- Everything above on a device or emulator. The 0.7.0 tree has not been built with Gradle or `flutter build` by X-ops; Kotlin widget code and the new locale resources have never been compiled or merged by aapt2 in a release build.
- All translations: no native review; layout of long Russian/French strings at 1.6x text is covered only by widget tests; Chinese/Korean fonts on devices untested.
- `etl-refresh` (never run on GitHub), `ios-build`, `android-apk` and `android-smoke` (no green GitHub run has ever reached the APK), the Fly/Render deploy configs, `PackInstaller` against real downloads and SQLite files, `DailyCapStore` persistence on a device.
- Server behaviour behind a real proxy (`CURBWATCH_TRUST_PROXY`, hop count), per-process rate limits with more than one worker, `/readyz` write path (it proves permissions, not that a write would succeed).
- That `tools/signing/release-cert.sha256` belongs to the keystore the owner will put in CI (the pinned certificate is from a sandbox key).
- The seed pack still predates the K parser rules; the dismissal, statute, fine and DOF-clock content is unchanged and unverified.

## 0.6.0 · 2026-12-01 · Spot likelihood, motion parking detection, settings hub, privacy vault, hardening (English-only)
Format: Keep a Changelog (Added / Changed / Fixed / Security / Not verified). Nothing in this section has run on a device. "Tests" means unit and widget tests run by `flutter test` and `pytest` on a development machine. Team structure and process: Masterfile section 19.

**Test counts (release gate 2026-12-01, taken on the tree BEFORE the pubspec bump to 0.6.0+6, so not the tagged tree; see Post-ship findings):** `flutter analyze` no issues; `flutter test` 578 passed, 0 failed; backend `pytest` 70 passed; `tools/verify_all.sh --quick` all gates pass. Counts are now generated by `tools/audit/counts.sh`; do not retype them.

### Added
- [DEPLOY] Team E, backend: `/readyz` (DB writable + required packs, 503 otherwise; for load balancers, the app never calls it), `/metrics` (Prometheus text, aggregate counters, optional bearer token), hardened Docker image (pinned python 3.12.8-slim-bookworm, non-root uid 10001, entrypoint volume chown, healthcheck, no access log), `backend/fly.toml`, `backend/render.yaml` (both set `CURBWATCH_TRUST_PROXY=1`, hops 1), `backend/.dockerignore`, `backend/README.md`, `etl/verify_pack.py` (truncated-pack guard), `.github/workflows/etl-refresh.yml` (weekly pack rebuild, optional GitHub Release), `requirements-dev.txt`.
- [API] Team E: per-client rate limits (GET 120/min, pulse 6/min, reports 6/min, other writes), body cap 8192 bytes (413), 429 with `Retry-After`, strict CORS (localhost only unless `CURBWATCH_CORS_ORIGINS`), security headers, optional trusted-proxy client IP, one-time warning when `X-Forwarded-For` arrives while trust is off. `/healthz` is exempt (`/readyz` is also limited since 0.7.0: 60/min per client).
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
- [REPO] 2026-12-01: the GitHub repository `CosmicGrub/bronx-curbwatch` now exists and `main` is pushed (first runs: v0.5.0 `46562489942`, v0.6.0 `46571802994`, fix `46573556108`). The push of tag `v0.6.0` was rejected by the proxy, so the tag exists in the local clone only. See Post-ship findings.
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

### Post-ship findings (2026-12-01, after tag v0.6.0; amended in place)
- [CI] **CI was red on every push, and v0.6.0 was tagged on a red build.** Run `46562489942` (v0.5.0 push): `Build release APK` failed with `error: invalid source release: 21` (workflow used Java 17, AGP 9 needs 21); `android-smoke` skipped. Run `46571802994` (tagged commit `db0446a`): `flutter test` failed in `android-apk` (`test/settings/presentation_test.dart` "About version matches pubspec"), so APK build, pinned-certificate check and `android-smoke` (the only emulator coverage) were skipped; `ios-build` failed at `pod install`; `backend` and `web-preview` green. Run `46573556108` (`5601ced`, the fix): `android-apk` now fails earlier, at `flutter analyze`: `5601ced` swept Team L's half-finished edits to `settings_registry.dart` into the commit (imports of `core/l10n/curb_l10n.dart` and `language_picker.dart`, a Language row) while `language_picker.dart` itself stayed untracked, so a clean checkout cannot compile. `ios-build` failed again at `pod install`. Net: no CI run has ever reached the APK build, signature check or emulator smoke on GitHub. The `android-apk` job is still red until `language_picker.dart` (and the rest of the settings/l10n work it belongs to) is committed or the import is removed.
- [VERSION BUG] **Settings > About showed 0.5.0 in the 0.6.0 APK.** `kAppVersionName` was not bumped with `pubspec.yaml` (0.6.0+6) and a test hard-coded the old string; the pre-bump gate run (578 tests) did not describe the tagged tree. Fixed in `5601ced` (constant 0.6.0 / build 6; the test string was edited by hand, so it is still a literal: a test that reads the version from `pubspec.yaml` is a 0.7.0 item). `tools/verify_all.sh` now fails unless pubspec, CHANGELOG top entry, `kAppVersionName`/`kAppBuildNumber` and the Masterfile header agree (the old "unreleased" exemption that hid this is gone).
- [TAG] Tag `v0.6.0` points at `db0446a` (not at the fix `5601ced`), is annotated locally, and was **not pushed**: the proxy rejected the tag push. Treat v0.6.0 as unreleased until CI is green on the exact tagged SHA; the owner decides between moving the tag after a green run and shipping the fix as 0.6.1 or 0.7.0.
- [CI FIX, pending commit] `build.yml`: new `gates` job runs `tools/verify_all.sh --ci` (full clone, history secret scan, PDF content check) and `android-apk` needs it; Flutter pinned to the exact local version 3.50.1 and checked against the local SDK by the gate; Gradle cache via `setup-java` and a pub-cache cache keyed on `pubspec.lock`; Java 21 kept; `ios-build` is `continue-on-error` until it is green once. `mobile/ios/Podfile` (from Flutter's template, `platform :ios, '15.5'`) and `IPHONEOS_DEPLOYMENT_TARGET = 15.5` address `google_mlkit_commons`; **never exercised on a Mac**.
- [GATES, pending commit] `tools/verify_all.sh`: PDF freshness is a content check (PDF Title carries the sha256 prefix of its `.md`, text must contain the pubspec version; `tools/audit/build_docs_pdf.sh` builds them) instead of file mtime; version agreement across four sources; rule-engine import purity with a visible exception file (`tools/audit/engine_import_exceptions.txt`: Team L's working tree makes `rule_evaluator.dart` import `l10n/curb_l10n.dart`, which board contract #6 forbids; decision needed); placeholder-text gate; reported counts gate (README markers vs `tools/audit/counts.sh`); SDK paths overridable (`FLUTTER_HOME`, `PUB_CACHE`, `ANDROID_HOME`). `tools/release_git.sh`: session trailer from `CURBWATCH_SESSION_URL`, `--only <areas>` for small per-area commits, real-clock timestamps only.
- [TEAM K, uncommitted] Sign classification (`backend/etl/sign_classes.py`, parser reserved-space rules, 104 real sign texts) and Android widget deadline fixes (`WidgetModel.kt`, `sessionDeadline`) are finished but not released; the seed pack is NOT rebuilt, so the +40 rules reach users only after an ETL run and a `bundledSeedRevision` bump. Measured on a fresh Bronx dump: 59,861 usable signs, 7,965 unparsed texts before the work (mostly bus panels and info signs), 469 now classed `verify_on_sign`. `tools/gaps/GAPS.md` K1 supersedes the "~131 unparsed signs / 17.2%" numbers.
- [RETRO] The post-0.6.0 retrospectives (teams A to X, K, R) produced a ranked list of 0.7.0 candidates: Masterfile section 22.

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
