# Bronx CurbWatch: Activity Tracking (steps and driven distance), design and audit

Written 2026-12-02 by the Activity Tracking team. Read-only on the repo; this is the only file written. Build read: 0.11.x tree (pubspec 0.11.0+15).

Tags: **VERIFIED** = read in this repo's code, or fetched from a primary source during this audit (source named). **SIMULATED** = measured by the simulation in section 2.6 (idealised noise, so a bound, not a field result). **INFERRED** = reasoned or from general knowledge, not confirmed by a fetch; must be checked by the field protocol (section 8.3) before the app states it to a user.

The permission that Android calls "all the time" location is written below as "the all-time location permission". The manifest gate (a test that fails if the manifest contains that permission's name, even in a comment) is respected: nothing in this plan adds it, and no manifest comment for this feature may spell it out.

---

## 0. Bottom line

1. **GPS is not a step counter and must never be shown as one.** Summing raw GPS fixes is badly wrong for walking: SIMULATED, a 1.4 m/s walk with 5 m white noise at 1 Hz over 30 minutes reads about 16.1 km for a true 2.52 km (+539%). Even correlated noise (the realistic case) gives +25% to +67%. Steps must come from the step sensor. GPS-plus-stride is only a fallback, always labelled "about", and has a floor of roughly +/-15 to 25% from stride variation alone.
2. **Steps need no new permission.** `android.permission.ACTIVITY_RECOGNITION` is already declared and already requested by the opt-in motion-parking feature (VERIFIED: `AndroidManifest.xml`, `activity_recognition_service.dart`). TYPE_STEP_COUNTER with periodic snapshots needs nothing else and no location. Recommended: a small Kotlin channel over TYPE_STEP_COUNTER, with WorkManager (already a dependency) taking delta snapshots; Recording API (Play services) as a later upgrade; Health Connect only as an optional, later, opt-in stage.
3. **Driven distance should integrate Doppler speed, not sum position chords.** SIMULATED: at 30 mph, 1 Hz, 5 m white noise, the raw chord sum is +15.1%, a 2-sigma threshold filter +11.5%, a constant-velocity Kalman filter +1.7%, Doppler speed integration -0.2%. Parked with 5 m noise for 10 minutes, raw chords add 5.3 km of phantom driving; Doppler with a zero-velocity floor adds 5 m. The design is a gated hybrid: Doppler integration primary, gated chord fallback, map-matching later.
4. **With foreground-only location the app can only record drives that the user starts inside the app (or taps a notification to start).** It cannot silently record a drive that began while the app was closed. That is a hard Android rule (section 4), not a build limitation. The honest feature is "Record this drive" plus Navigation sessions, with per-trip "recorded / partial / not recorded" labelling. Daily steps are unaffected (sensor, no location).
5. **Privacy default:** off by default, on-device only, no coordinates stored at all for odometer and step totals, trips auto-delete after 90 days (steps by day 400 days), one-tap export of the owner's own file, covered by the existing "Delete all my data". Nothing is sent. Play Data safety: on-device-only processing needs no disclosure (VERIFIED, Play help), but the policy text must still say so.
6. **A repo gap blocks the data model:** the encrypted user DB is created with `version: 1` and an `onCreate` only (`local_curb_db.dart`). New tables need a version bump and an `onUpgrade`, with a migration test. This is Stage 0.
7. **A free real odometer exists in the car:** the Car App Library `CarInfo.addMileageListener` (needs `com.google.android.gms.permission.CAR_MILEAGE`, Android Auto only, Car API level 3, data depends on the car) (VERIFIED, Android developer docs). The app is already an Android Auto app. Optional Stage 5, no GPS, no location permission.

---

## 1. What the repo has today (VERIFIED by reading)

| Piece | File | Fact that matters here |
|---|---|---|
| GPS stream for guidance | `core/nav/foreground_location.dart`, `features/nav/nav_screen.dart` (`GeolocatorNavPositions.stream`) | Geolocator `getPositionStream` with `AndroidSettings` + `ForegroundNotificationConfig`, accuracy `bestForNavigation`, distanceFilter 3 m. Geolocator's own location-type foreground service lives exactly as long as the stream subscription. No separate tracker. |
| Fix type | `features/nav/nav_controller.dart` `NavFix` | Carries only lat, lng, speedMps, heading, accuracyM. **No timestamp, no speedAccuracy, no isMocked.** An odometer needs all three; `NavFix` and `_fix()` must be extended, or the odometer must subscribe to the same stream upstream of `_fix`. |
| Fix rate | `core/nav/fix_rate.dart` | distanceFilter 10 m stopped, 2 m near a turn, 4 m normal, 8 m above 20 m/s. A distance filter is fine for an odometer if speed is integrated with real timestamps (not "per fix"). |
| Dead reckoning | `core/nav/dead_reckoning.dart` | Projects a position from the last fix for up to 60 s, speed clamped to 1..45 m/s, always flagged `estimated`. **Must not feed an odometer** (display only). |
| Foreground gate | `core/location/foreground_gate.dart` | Every non-user-action GPS read is gated on `AppLifecycleState.resumed`. The activity feature must go through it, except inside an active user-started foreground service. |
| Short speed feed | `core/location/speed_feed.dart` | Medium-accuracy stream, 10 s interval, filtered by `speedAccuracy <= 5`, hard cap 10 min. Pattern to reuse for a "still moving?" check; too coarse for an odometer. |
| Haversine | `core/location/geo_utils.dart` | R = 6371008.8 m. Spherical-vs-WGS84 error at Bronx latitude is under 0.3% (INFERRED, hand-computed: meridional radius about 6,362.7 km, prime-vertical about 6,387.3 km, versus 6,371.0 km). Negligible next to GPS error; do not bother with Vincenty. |
| Activity Recognition | `core/location/activity_recognition_service.dart`, `ActivityTransitionReceiver.kt`, `parking_detector.dart` | Transition API (IN_VEHICLE, WALKING, RUNNING, STILL, ON_BICYCLE; enter/exit). Events carry activity, transition and time only; **no location is read** (the receiver was deliberately stripped). Runtime permission via `permission_handler`. Queues events while Flutter is dead and replays on `drainEvents`. Reusable as-is for classification. |
| Bluetooth car cue | `bluetooth_auto_pin_service.dart`, `BluetoothAclReceiver.kt` | Opt-in car-stereo connect/disconnect. A strong "this is my car" signal for vehicle attribution. |
| Manifest | `AndroidManifest.xml` | Declares FINE and COARSE location, FOREGROUND_SERVICE and FOREGROUND_SERVICE_LOCATION, ACTIVITY_RECOGNITION (both the platform and the gms variant), BLUETOOTH_CONNECT, POST_NOTIFICATIONS, SCHEDULE_EXACT_ALARM, RECEIVE_BOOT_COMPLETED, WAKE_LOCK. The all-time location permission is absent and a test (`xb_automation_native_test.dart`) enforces it, plus that the two receivers never touch `LocationManager`. |
| Storage | `core/storage/local_curb_db.dart` | SQLCipher user DB (`sessions`, `vault`, `settings`, profile table), `version: 1`, `onCreate` only, no `onUpgrade`. Sessions store lat/lng, plate. |
| Vehicle | `core/nav/vehicle_profile.dart` | `VehicleProfile` is dimensions only (car or truck), has no id, no name, no odometer. Plate lives on sessions and the profile table. Per-vehicle odometer needs a local vehicle id. |
| Export / wipe | `core/privacy/data_export.dart`, `data_wipe.dart` | Export is a JSON plus photos zip the user shares; wipe runs hooks (`stopBackgroundWork`, etc.) and verifies no residue. New tables must be added to both, and to the residue check. |
| Privacy policy | `docs/PRIVACY_POLICY.md` | Draft. States location is read only while the app is open, with the single navigation exception, and that positions are not stored or sent. **Storing trips changes "positions are not stored"; the policy needs a new section before this ships.** |
| Deps | `pubspec.yaml` | geolocator `>=13 <15` (latest on pub.dev is 14.1.2, 2026-10-19: VERIFIED), permission_handler, workmanager ^0.10.10, sqflite_sqlcipher, share_plus. `minSdk 26`, `targetSdk 36`. |

---

## 2. Driven distance (odometer)

### 2.1 What error to expect (numbers I can justify)

- GNSS sports watches, 8 models, distance MAPE overall 3.2% to 6.1%; open track 0.9% to 4.1% (slight overestimate); urban and forest courses 3.5% to 8.9%, generally an **underestimate**, "might be underestimated by up to 9%" (VERIFIED: JMIR mHealth 2020;8(6):e17118). Watches are not phones and runners are not cars, but this is the best fetched evidence that urban canyons bias distance low and open sky is within a few percent.
- Mobile apps measuring distance: mean percentage errors 2% to 10% in a systematic review cited by the same paper (VERIFIED as cited there; I did not read the review itself).
- Android `Location.getAccuracy()` is a 68% radius, not a maximum (INFERRED from the platform reference; the page fetch returned only the index, so this is general knowledge). So a "5 m" fix is outside 5 m about one time in three. Gating at 30 m rejects gross errors; it does not make the rest exact.
- Therefore the targets this design commits to (design targets, not measured; the field protocol decides whether they hold):
  - open road, good sky, Doppler-integrated: within **+/-2%** of a surveyed or route-planner distance;
  - Bronx street grid and under the Cross Bronx / Major Deegan elevated sections: within **+/-5%**, biased low;
  - any trip with a gap longer than 120 s is labelled "partial" and is not offered as an exact distance.
- The vehicle's own odometer is not ground truth either; tyre size and calibration move it by a few percent (INFERRED). The protocol therefore uses a route of known length and compares both.

### 2.2 Algorithm: `TripOdometer` (pure Dart, deterministic, injected clock, unit-testable)

Input per fix: lat, lng, accuracyM, speedMps, speedAccuracyMps (nullable), timestamp (device-clock monotonic where available), isMocked.

1. **Reject** the fix (count it in `rejected`, add nothing) if any holds:
   - `isMocked` is true (geolocator exposes it; INFERRED for v14, verify the field name when implementing);
   - accuracyM > 30 m (drive) or no accuracy value;
   - timestamp is not strictly later than the previous accepted fix, or the fix is older than 5 s when it arrives;
   - implied speed from the previous accepted fix > max(1.5 x reported speed + 5 m/s, 3 m/s) or > 55 m/s (about 123 mph). This kills multipath teleports.
2. **Stationary floor (zero-velocity update):** if reported speed < 0.5 m/s (or < 0.3 when speedAccuracy is good), add 0 and hold the anchor. This is the single most important rule for parking (SIMULATED, section 2.6).
3. **Increment, primary (Doppler):** if speedAccuracy is present and <= 1.0 m/s, `d = 0.5 x (v_prev + v_cur) x dt` with dt capped at 5 s. Doppler speed comes from carrier-phase and Doppler measurements and has far lower noise than position differences (INFERRED; the simulation assumes 0.15 m/s white noise, which is optimistic; real chip smoothing and urban multipath add bias).
4. **Cross-check:** compute the chord `c` between the two accepted positions. If `|d - c| > max(3 x accuracyM, 0.25 x d)`, the two disagree: if speedAccuracy is good keep `d` and count a `disagree` event, otherwise use `min(d, c)`. A trip with more than 10% disagree events is labelled "low confidence".
5. **Increment, fallback (no usable speed):** chord `c` only if `c > 2 x max(accuracyM_prev, accuracyM_cur)` from the last *accepted anchor*, then move the anchor. This is the threshold filter; SIMULATED +11.5% at 5 m white noise, so it is a fallback only, and the trip is labelled "estimated".
6. **Smoothing:** none on the number the user sees beyond the rules above. A Kalman filter is worth having only for map display and for the map-matching stage (section 2.4); as a distance accumulator it still carried +1.7% (5 m) to +4.3% (10 m) in simulation and +83% when walking, so it is not used for the sum.
7. **Gaps (tunnels, garages, urban canyon):**
   - `dt <= 5 s`: normal.
   - `5 s < dt <= 120 s` with good fixes on both sides: add the chord (a straight line is the minimum possible road distance, so this under-counts, never over-counts) and mark the trip `gap_bridged`. With the road graph present (Stage 4) add the shortest-path length between the two snapped points when it is at most 1.5 x the chord, else the chord.
   - `dt > 120 s`: add nothing, mark `partial`. Never use `DeadReckoning` here.
8. **Trip boundaries:** start when (a) the user taps Record or Navigation starts, and (b) speed has been >= 4 m/s for 20 s (so a person sitting in a stopped car does not start a trip). End when the user taps End, Navigation ends, or speed < 0.5 m/s continuously for 180 s, or Activity Recognition reports exit IN_VEHICLE then STILL/WALKING for 120 s (reuse `ParkingDetectorConfig.minStop`-style constants), or the foreground service stops. Discard trips under 150 m or 60 s as noise.
9. **Parked / garage:** inside a garage GNSS usually stops delivering fixes or delivers fixes with accuracy > 50 m. Both are rejected by rule 1, and rule 2 holds the anchor. A car creeping in a garage at 2 m/s with no GNSS is simply not counted (honest: under-count, labelled by the `partial` flag if a gap exceeded 120 s). Never count Bluetooth-connected-but-parked time, and never count while `speed < 0.5`.
10. **Passenger problem (cannot be solved by GPS):** a taxi, bus or friend's car produces identical GPS. Activity Recognition IN_VEHICLE also fires for buses. Attribution rule: a trip counts toward a vehicle's odometer only if (a) the car-stereo Bluetooth device the user chose is connected, or (b) it was started by "Record my drive in [vehicle]" or by Navigation in drive mode. Otherwise it is stored as a "Ride" with no vehicle and excluded from every vehicle odometer. The user can reassign a trip. Say this in the UI copy.

### 2.3 Haversine versus path, in one paragraph

Haversine is the great-circle distance between two points; summing it over consecutive fixes is the path length of the polyline. The per-segment spherical error at Bronx latitude is under 0.3% (INFERRED). The real error source is the polyline itself: noise inflates it (each noisy segment is longer than the true one by about sigma_across squared over twice the segment length, which is why slow movement is hit hardest), while chord-cutting on curves and signal loss deflate it. Integrating Doppler speed avoids both because it does not use position at all; the position chord is then only a sanity check.

### 2.4 Map-matching (Stage 4, optional, offline)

`RoadGraph.snap()` and the router already exist (`core/nav/road_graph.dart`, `router.dart`). A light Hidden-Markov (Newson and Krumm style) matcher over the on-device graph can replace chord sums with along-edge distance, which removes cross-track jitter and cut-corner bias. Honest limits: (1) the graph is NYC only, so elsewhere fall back to Doppler; (2) in the Bronx, elevated and parallel roads (Major Deegan, Cross Bronx and their service roads, Bruckner, Harlem River Drive) are within 20 to 40 m of each other, so a wrong snap changes road class but not much distance; accept a snap only when it is the unique candidate within max(15 m, 2 x accuracy) or when HMM confidence is high; (3) it costs CPU and a little battery, so run it on trip end over the buffered trace, not per fix. Expected gain: INFERRED to be about 1 to 3 percentage points in urban canyons; unproven until the field test. Do not build it before the field test shows the Doppler hybrid misses its targets.

### 2.5 Drift and bias to disclose

- Underestimates in urban canyons (up to about 9% in the cited watch study).
- Tunnel and garage gaps are under-counted by design.
- A phone on a dashboard mount with a poor sky view loses accuracy.
- Power saving, if the user restricts the app, can thin fixes; `BatteryGuard` already detects restriction (VERIFIED) and the activity screen should reuse its prompt.
- The odometer is a **trip-meter sum of recorded drives**, not the car's odometer. Label it "Recorded driving" and show "N of M days fully recorded" so a gap is visible rather than hidden.

### 2.6 Simulation that supports the numbers (SIMULATED; script run in this audit)

Idealised: straight line, 1 Hz, Gaussian position noise (sigma per axis), Doppler speed noise 0.15 m/s white, 200 trials. "AR(1) tau 20 s" is correlated noise, the more realistic case.

| Scenario (true distance) | Raw chord sum | 2 sigma threshold | Doppler integral | Doppler + 0.3 m/s floor | Kalman CV |
|---|---|---|---|---|---|
| Drive 13.4 m/s, 600 s (8,040 m), sigma 5, white | +15.1% | +11.5% | -0.2% | -0.2% | +1.7% |
| same, sigma 5, AR(1) tau 20 | +0.5% | +0.5% | -0.2% | -0.2% | +0.1% |
| same, sigma 10, white | +60.2% | +33.5% | -0.2% | -0.2% | +4.3% |
| Walk 1.4 m/s, 1800 s (2,520 m), sigma 5, white | +539% | +287% | -0.1% | -0.1% | +82% |
| same, sigma 5, AR(1) tau 20 | +66.6% | +7.4% | -0.1% | -0.1% | +16.7% |
| same, sigma 3, AR(1) tau 20 | +25.1% | +4.2% | 0.0% | 0.0% | +7.2% |
| Parked 600 s, sigma 5, white (true 0 m) | 5,312 m | 3,041 m | 36 m | 5 m | 1,341 m |
| Parked 600 s, sigma 5, AR(1) tau 20 | 1,173 m | 197 m | 36 m | 5 m | 578 m |

Reading it honestly: the Doppler rows are a lower bound on error because real Doppler speed has bias that this model does not include (chipset smoothing, multipath, speed derived from fused rather than raw GNSS). Correlated noise hides the raw-chord problem on a fast straight drive but not for walking or parking. The practical conclusion (do not sum raw chords; always have a zero-velocity floor) holds across every row.

---

## 3. Steps

### 3.1 Options compared

| Option | How | Accuracy | Permission cost | Works with app closed | Cost to build | Verdict |
|---|---|---|---|---|---|---|
| **A. TYPE_STEP_COUNTER** (hardware pedometer), snapshots | Small Kotlin channel `com.bronxcurbwatch/steps`: register a listener, take the first event, unregister; WorkManager every ~15 min plus on app open | Phone in pocket: iPhone SE MAPE under 3% in all carry positions for treadmill 3.2 km/h and faster and for free walking; Samsung Galaxy S6 Edge only at 4.8 and 6.0 km/h and free walking (VERIFIED, PubMed 29460319, accelerometer apps, so a proxy for the Android sensor, not the same thing). Plugin README warns some Samsung phones do not support it (VERIFIED, pub.dev). | `ACTIVITY_RECOGNITION` runtime ("Physical activity"), **already declared and already requested by the motion feature** (VERIFIED). No location. No new manifest line. | Counter is cumulative since reboot (VERIFIED, Android guide). The same guide says it "should only count steps while the sensor listener is registered" and recommends a foreground service or WorkManager reads. Whether the hardware keeps counting between snapshots on every device is **INFERRED yes, must be field-tested** (F4). | S (about 150 lines Kotlin, 150 Dart, tests) | **Recommended v1** |
| A'. `pedometer` plugin 4.2.0 (2026-02-24, VERIFIED) | `Pedometer.stepCountStream`, `pedestrianStatusStream` | Same sensor | Same | Only while the Dart stream is subscribed; steps since boot; steps before install not counted (VERIFIED README). A WorkManager background isolate would need plugin registration there, an extra failure point. | XS | Acceptable for the live "steps today" tick while the screen is open; do not rely on it for background totals. Prefer one code path (own channel) unless time is short. |
| **B. Recording API** (`LocalRecordingClient`, `play-services-fitness:21.2.0`) | Kotlin channel: `subscribe(TYPE_STEP_COUNT_DELTA)` once, `readData` with daily buckets | Same underlying sensor, battery-efficient (VERIFIED: Android docs) | `ACTIVITY_RECOGNITION` only (VERIFIED). Needs Google Play services at `LOCAL_RECORDING_CLIENT_MIN_VERSION_CODE` (VERIFIED). | Docs describe background collection; they do not state explicitly that it continues with the process dead. **INFERRED yes, verify (F4).** Keeps 10 days; unsubscribing discards data; Google suggests WorkManager to copy it periodically (VERIFIED). | M (new dependency, GMS gating, fallback to A) | **Stage 3 upgrade.** Replaces Google Fit APIs, which are supported to end of 2026 (VERIFIED). No pub.dev plugin was verified for it, so a small channel is needed. |
| **C. Health Connect read** (`health` 14.0.0 on pub.dev, VERIFIED) | `READ_STEPS`, aggregate not readRecords to avoid double counting | Best de-duplication across sources (watch, phone) | `android.permission.health.READ_STEPS` (VERIFIED), Play Console declaration of the data types (VERIFIED), a permission-rationale screen showing the same privacy policy (VERIFIED). Built in on Android 14+; separate app on 13 and below (VERIFIED). Reads only 30 days before first grant without the history permission (VERIFIED). | Background read is a separate feature check (VERIFIED) | M to L: manifest changes, Play review, rationale activity, plugin size | **Optional, opt-in, last.** It crosses the app's data stance (a cross-app health store, a Play health declaration) for little gain once A or B work. Revisit only if users ask to include a watch. |
| **D. GPS distance divided by stride** | Walking-mode navigation distance (Doppler) / stride | Distance side can be about +/-2% (section 2). Stride side: in one gait paper the step-length-to-height ratio ranged from about 0.33 to 0.55 across speeds and people, so a single constant is wrong by up to roughly +/-25% (VERIFIED from PMC5948631 Table 1 reading; that paper does not give the common 0.413 constant). | None beyond location | Only while the app is open or Navigation is on, so it misses most of the day | S | **Fallback only**, shown as "about N steps (estimated from walking distance)" and never mixed into the sensor total for the same time window. |

### 3.2 Stride-length model (needed for D, for "steps to miles", and for the "how far did I walk" line)

- Default: step length = **0.415 x height for men, 0.413 x height for women, 0.414 x height if unspecified** (INFERRED: this widely used rule of thumb is not supported by anything fetched in this audit; the one paper read showed ratios of 0.33 to 0.55, so treat it as a population average with large individual spread). Walking stride (two steps) is twice that.
- Speed or cadence adjustment of step length is tempting but nothing fetched validates a formula; **do not ship cadence modelling in v1**. Ship the constant plus a user override.
- **User override:** Settings > Activity > "Your step length". Two ways to set it: type it, or "Calibrate": the user walks 20 m or 50 steps along a measured line while the app counts sensor steps and shows `length = distance / steps`. Calibration, stored locally, always beats the height formula. Height itself is optional and stays on the phone.
- Steps to distance for display: `miles = steps x step_length`; label "estimated".

### 3.3 Step data rules

- Baseline handling: store `(boot_count, counter_value, elapsed_realtime_ms, wall_ms)` per snapshot. If `boot_count` changed or the value dropped, start a new baseline and count the new value as steps since boot. `Settings.Global.BOOT_COUNT` (API 24+) detects reboot (INFERRED from platform knowledge; confirm on a device, fall back to "value decreased").
- Attribute the delta between two snapshots to the local day(s) it spans by splitting at midnight proportionally to time only if the gap is under 30 minutes; for longer gaps put it in the day of the later snapshot and mark the day "approximate". Never invent hourly detail.
- If the sensor is missing (`getDefaultSensor` null), say so and offer D or nothing. Do not silently show zero.
- Android does not give steps taken before install or while the listener could not run. Say so in the UI ("counts from when you turned this on").

---

## 4. Activity classification (still / walking / driving)

Free, on-device options:

| Method | Needs | Accuracy / notes |
|---|---|---|
| **Play services Activity Recognition Transition API** (already in the app) | `ACTIVITY_RECOGNITION` runtime permission plus the gms permission (both declared); `play-services-location` (already at 21.3.0); Play services on the device | Types: IN_VEHICLE, ON_BICYCLE, RUNNING, STILL, WALKING with enter and exit; latency varies by device, no figure published (VERIFIED, Android docs). Delivered to a PendingIntent receiver, so it works with the process dead (the repo's receiver already relies on this; Android docs do not state it, INFERRED and consistent with the repo design). IN_VEHICLE includes buses; it cannot tell taxi from own car. |
| Step sensor cadence | Same permission | WALKING = step counter advancing at 1.2 to 2.5 steps/s. Works without Play services. A reasonable secondary signal. |
| GPS speed bands (only when GPS is already on) | Location in foreground | < 0.5 m/s still; 0.5 to 2.5 m/s walking; 2.5 to 7 m/s ambiguous (running, bicycle, slow traffic); > 7 m/s sustained 20 s driving. Cheap, no extra permission, but wrong in traffic jams and at lights; use it to *confirm*, not to start, a drive. |
| Bluetooth car-stereo state (existing opt-in) | `BLUETOOTH_CONNECT` (declared) | The best "this is my car" cue; not an activity classifier. |

Design: classification is a vote, not a model. `Mode = driving` if (AR in IN_VEHICLE or Bluetooth car connected or navigation in drive mode) **and** GPS speed confirms (>= 4 m/s for 20 s). `walking` if AR WALKING or step cadence confirms. Otherwise `still`. Disagreement is stored as `mode_confidence = low`. Accuracy of this vote is not claimed; the field protocol measures it (F6).

Non-Play-services phones: AR is unavailable (the repo's `isSupported` already returns false); the app falls back to step cadence and GPS speed, and says "motion detection needs Google Play services".

---

## 5. Battery and permissions (foreground-only, precisely)

### 5.1 What Android allows without the all-time location permission

POSSIBLE (all VERIFIED unless tagged):

1. GPS fixes while an activity of the app is visible ("while in use").
2. GPS fixes with the screen off or another app in front **only** while a foreground service of type location is running **and was started while the app was visible**. This is exactly what Navigation does today. The restriction page states that foreground services needing while-in-use permissions (location included) cannot be *created* from the background, even when a background-start exemption applies; on Android 14+ with a target of 34 or higher the creation throws a `SecurityException` (Android docs, "Restrictions on starting a foreground service from the background"). Target SDK here is 36.
3. A foreground service may be started from a **notification tap** or an app-widget interaction, which counts as being in the foreground for this purpose (same page).
4. Activity Recognition transitions and WorkManager step snapshots in the background (no location read).
5. The Play Console location foreground-service declaration requires a described use case, impact if interrupted, and a demo video; the listed location use cases are user-initiated location sharing, navigation (driving directions or ride tracking) and geofencing (VERIFIED, Play Console help). Play policy adds that foreground services must start from a user-initiated in-app action and stop when it finishes (VERIFIED, Play location policy page).

NOT POSSIBLE:

1. Recording a drive that began while the app was closed. A location foreground service cannot be started from the background without the all-time permission; Activity Recognition is on the exempt list for starting a foreground service, but the while-in-use rule above overrides that for location type. The location special case that lifts it needs the all-time permission (VERIFIED, same page). So "your drive was recorded automatically" cannot be built under this stance.
2. Geofence-style "you left home" distance capture. Same reason.
3. Any odometer from raw GPS between the moment you park and the moment you next open the app.
4. Reading position in the background to attribute steps to places. (Steps need no position; do not add it.)

### 5.2 What a never-background design loses, stated for the user

- Drives you did not start in the app are not in "Recorded driving". The app can still know *that* a drive happened (Activity Recognition events, time only) and say "A drive was detected at 4:12 pm but not recorded. Tap to add it manually (distance unknown)." Do not guess a distance.
- Daily step totals are unaffected.
- Partial coverage is shown, not hidden: "Recorded driving covers 5 of 9 drives this week."

### 5.3 The modes (all opt-in, all visible)

| Mode | Trigger | Location | Foreground service | Battery |
|---|---|---|---|---|
| Steps | Switch on in Settings > Activity | none | none | WorkManager about every 15 min, one sensor read; negligible (INFERRED; measure in F7) |
| Drive recording during Navigation | Existing Navigation Start | existing stream | existing | already accepted; the odometer is a consumer of the same fixes, so **zero extra GPS cost** |
| "Record this drive" | One tap; sheet states "keeps GPS on until you tap End" | `getPositionStream`, accuracy `high` (not bestForNavigation), 1 Hz target, distanceFilter 0 so Doppler can be integrated | Same geolocator location-type service, same ongoing notification with a visible End action | The main cost; target under 6% per hour screen-off (INFERRED, measure in F7) |
| "Driving? Tap to record" nudge | Activity Recognition `enter IN_VEHICLE` while app closed | none until tapped | Started by the user's tap on the notification (exempt, VERIFIED) | none until tap; first minutes are lost and labelled |

Rules: every GPS read in this feature is either inside the user-started foreground service or goes through `ForegroundGate`; a hard cap (for example 4 h) stops the service with a notification; Doze or battery restriction handled by the existing `BatteryGuard` prompt; the service is stopped on End, on the speed-below-0.5 m/s timeout, on cap, on "Delete all my data" (add to `WipeHooks.stopBackgroundWork`).

### 5.4 Manifest and Play

- No new permission for steps (A) or classification. `ACTIVITY_RECOGNITION` is already there.
- If Stage 5 (car odometer) ships: add `com.google.android.gms.permission.CAR_MILEAGE` (VERIFIED name, Android Auto). It is not a location permission.
- Do not write the all-time location permission's name in any manifest comment (the test reads the whole file). Use "no all-time location" wording.
- The existing foreground-service declaration in Play Console currently says navigation. If "Record this drive" ships, the declared use case should be navigation with ride/trip tracking and the demo video must show the user tapping Record (the Play help page lists "ride tracking" under navigation; whether Play accepts a standalone trip recorder under that heading is **INFERRED**, so ship recording first inside the Navigation screen and keep the video honest).

---

## 6. Data model (all on-device, SQLCipher user DB)

### 6.1 Stage 0 prerequisite (VERIFIED gap)

`local_curb_db.dart` opens the user DB with `version: 1` and only `onCreate`. Add `onUpgrade` and bump to version 2 (or keep activity data in a *second* encrypted DB file `curbwatch_activity.db`, opened with the same keystore key, so an activity bug can never corrupt the sessions/vault DB; recommended, costs one more `UserDbMigrator` call). Whichever route, add: a migration test from v1, a residue check in `DataWiper`, a row in the export, and a place in the privacy-regression canary test (put a coordinate and a plate canary through the new sinks).

### 6.2 Tables

```sql
CREATE TABLE act_vehicle(
  id TEXT PRIMARY KEY,            -- random uuid, local only
  label TEXT NOT NULL,            -- "My Corolla" (free text, never exported to any server)
  kind TEXT NOT NULL,             -- car | truck | other
  bt_device TEXT,                 -- the car-stereo device the user already chose (nullable)
  created_at INTEGER NOT NULL,
  archived INTEGER NOT NULL DEFAULT 0);

CREATE TABLE act_trip(
  id TEXT PRIMARY KEY,
  mode TEXT NOT NULL,             -- drive | walk | ride
  vehicle_id TEXT REFERENCES act_vehicle(id) ON DELETE SET NULL,
  started_at INTEGER NOT NULL,    -- epoch ms
  ended_at INTEGER NOT NULL,
  distance_m REAL NOT NULL,
  moving_s INTEGER NOT NULL,
  method TEXT NOT NULL,           -- doppler | chord | mixed | mapmatched | manual
  quality TEXT NOT NULL,          -- full | gap_bridged | partial | low_confidence
  rejected_fixes INTEGER NOT NULL DEFAULT 0,
  source TEXT NOT NULL,           -- nav | record | notification | manual
  note TEXT);                     -- optional, user typed

CREATE TABLE act_steps_day(
  day TEXT PRIMARY KEY,           -- local date YYYY-MM-DD
  steps INTEGER NOT NULL,
  method TEXT NOT NULL,           -- counter | recording_api | gps_estimate
  approximate INTEGER NOT NULL DEFAULT 0,
  updated_at INTEGER NOT NULL);

CREATE TABLE act_step_snap(      -- tiny working table, pruned to the last 48 h
  at_wall INTEGER NOT NULL, at_elapsed INTEGER NOT NULL, boot_count INTEGER, counter REAL NOT NULL);

CREATE TABLE act_odo(            -- per-vehicle running total, derived but cached
  vehicle_id TEXT PRIMARY KEY REFERENCES act_vehicle(id) ON DELETE CASCADE,
  total_m REAL NOT NULL, last_moved_at INTEGER, baseline_m REAL NOT NULL DEFAULT 0);

CREATE TABLE act_trace(          -- OPTIONAL route history, off by default, see below
  trip_id TEXT NOT NULL REFERENCES act_trip(id) ON DELETE CASCADE,
  seq INTEGER NOT NULL, t_ms INTEGER NOT NULL, lat_e5 INTEGER NOT NULL, lng_e5 INTEGER NOT NULL,
  PRIMARY KEY(trip_id, seq));
```

Notes: there are **no coordinates in `act_trip`, `act_steps_day`, `act_odo`**. The odometer and the steps do not need a place. `act_trace` exists only if the user turns on "Keep route lines", is thinned to one point per 10 s and rounded to 5 decimals, and is auto-deleted after 7 days. The existing `sessions` table already stores where the car is parked; do not copy that into trips.

### 6.3 Retention defaults (recommended; the user can shorten or extend)

| Data | Default | Rationale |
|---|---|---|
| Raw fixes | Never stored (processed in memory per trip) | Minimisation |
| `act_trace` route lines | Off; if on, 7 days | Highest re-identification risk |
| `act_trip` | 90 days, then deleted (summary roll-up into `act_odo` keeps the running total) | Enough for reminders and a quarter's view |
| `act_steps_day` | 400 days | No location, low sensitivity, useful year-on-year |
| `act_step_snap` | 48 hours | Working data |

A daily prune runs on app open and in the WorkManager task; "Delete activity data" (separate from "Delete all my data") truncates all five tables and cancels the work.

### 6.4 Export and delete

- Export: a `curbwatch_activity.json` plus optional `trips.csv` (id, mode, vehicle label, start, end, distance in metres, quality) written to the cache dir and handed to `share_plus`, like `DataExporter` does, added to `DataWiper.tempPatterns` so the cache copy is erased (VERIFIED pattern). Format name and version in the file, same convention as `curbwatch-export` v1. No install id, no token.
- Delete: `DataWiper` gets the new tables in its residue check (it already fails the step when rows remain, VERIFIED), and `stopBackgroundWork` cancels the step task and any trip service.

### 6.5 Optional anonymous aggregates (only if the owner later opts in; default none)

The standing stance (MASTERFILE section 25 and the contribution pipeline paragraph, VERIFIED): only anonymous aggregates with k >= 5 different reporters may leave the phone, with a daily-rotating reporter id, hour-rounded time, banded or noised counts and a linkage test. Applying that to activity data:

Could be aggregated without re-identification risk (still needs the linkage test and a lawyer's read):
- Per-day, per-borough-level count of active contributors (a number, not a distance), banded.
- A banded distribution of daily step counts (for example 0 to 2k, 2k to 5k, 5k to 8k, 8k to 12k, 12k+) per borough per week, published only when at least 5 contributors fall in the cell. Very low value for the app's mission; the owner should expect to decline this.
- Nothing about drive speed, routes, start or end area, time of day finer than a week, or vehicle.

Must never be aggregated or sent: trip start/end, any coordinates or segment ids derived from trips, trip counts per hour, vehicle labels, odometer readings, the park-to-drive transition times (they reveal when a home is empty), and anything that could be joined to the existing curb-segment departure ping. Mixing the activity stream with the departure ping would let a server link "left spot X" to "drove 3.2 mi", which re-identifies; keep them structurally separate, with no shared id.

Recommendation: ship v1 with **no network path at all** for this feature, enforced by the existing runtime host allowlist and a canary test; aggregates are a separate owner decision.

---

## 7. UI (Flutter, on the existing Settings and Home structure)

Reuse the settings registry (`features/settings/settings_registry.dart`) and the motion-parking section style. Everything is off until the user turns it on.

1. **Settings > Activity (off by default).** Three independent switches: "Count my steps", "Record drives I start", "Keep route lines (off)". Each shows what permission it uses and what it cannot do, in plain words (copy below). Height and step length with a Calibrate button.
2. **Activity tab (or a card on the parked screen), two segments: Today and Trips.**
   - Today: steps (with "counted by your phone's step sensor" or "estimated", never silent), miles driven recorded, miles walked (steps x step length, labelled estimated).
   - Week: seven bars for steps, seven for recorded miles, a "coverage" dot per day (full, partial, none).
3. **Trips list:** date, mode icon (car, walk, ride), vehicle label, distance in mi (km by locale), duration, a quality chip ("Full", "Gap in tunnel", "Partial", "Estimated"). Swipe: reassign vehicle, mark "I was a passenger" (moves to ride), delete. Tap shows facts only (no map unless route lines are on). Export and Delete buttons at the bottom.
4. **Per-vehicle odometer card:** vehicle label, "Recorded since [date]: 1,284 mi", "Last moved: 2 days ago", an editable "Starting reading" so the user can add the car's real odometer (`baseline_m`) and see a combined figure with the label "approximate; recorded driving only". For vehicles with Stage 5, show "from your car" (the real odometer) instead and say so.
5. **Parking-time reminders without ticket risk:** the 7-day guard in `rule_evaluator.dart` and `alarm_scheduler.dart` currently runs on parked wall-clock time. With an odometer the app can show "This vehicle has not moved in 5 days" using `last_moved_at` (a trip of at least 150 m attributed to that vehicle) and fire the existing move-your-car style reminder. Be strict about wording: the app reports what it **recorded**, never that the car has or has not legally moved (a drive the app did not record, such as someone else driving it, is invisible). The reminder text must say "The app has not recorded this vehicle moving since ..., check it". This is advice, not proof, and must not be offered as evidence in a summons defense.
6. **Honest copy (draft):**
   - Steps: "Counts steps with your phone's built-in step sensor. Nothing leaves your phone. This needs Android's Physical activity permission. It does not use your location."
   - Drives: "Records the distance of drives you start in the app. Your location is read only while you are recording, and a notification shows while it is on. CurbWatch does not track you when the app is closed, so drives you did not start here are not counted."
   - Limits: "Distance can be off by a few percent, and more in tunnels or tall-building areas. Passengers in a taxi or bus are not counted as driving your car."
   - Delete: "Delete activity data" and "Export my activity (a file you keep)".

A live, interactive markup of these screens should accompany the build task (the owner's standing preference for new app feature work); this report only specifies content.

---

## 8. Legal and privacy review (not legal advice; one lawyer review is already on the owner's list)

### 8.1 Position

Location history is sensitive and step data is fitness information. The design therefore collects nothing off the phone, stores no coordinates by default, defaults every switch off, and auto-deletes. That puts the app in the strongest available position under each regime below, but a policy statement is still required because the existing text says positions are not stored.

### 8.2 By regime

| Regime | What applies | Design response | Status |
|---|---|---|---|
| **Google Play Data safety** | "Collect" means transmitting data off the device; on-device-only access and processing does not need to be disclosed; precise location is anything below 3 square km; Fitness info is exercise or other physical activity (all VERIFIED, Play help 10787469). | Keep activity strictly on-device (no SDK that transmits). Declaration of this feature: none required while true. Still describe it in the privacy policy. Re-check if aggregates are ever added. | VERIFIED |
| **Play location policy** | Prefer foreground over background; foreground services start from a user-initiated in-app action and stop when finished; a prominent in-app disclosure is required for background location, which the app does not use (VERIFIED). | No all-time permission; trips are user-started; disclosure screen anyway before first Record (good practice, not required). | VERIFIED |
| **Play foreground-service declaration** | Describe use, impact, video, pick use case (VERIFIED). | Update the declaration text and video if "Record this drive" ships (section 5.4). | VERIFIED |
| **Health Connect (only if C is built)** | Declare data types in Play Console, matching manifest, rationale screen showing the privacy policy (VERIFIED). | Not in v1. | VERIFIED |
| **California (CCPA/CPRA)** | A consumer's precise geolocation is listed as sensitive personal information (VERIFIED, privacy.ca.gov). The statutory definition uses a 1,850-foot radius (INFERRED from general knowledge; the statute fetch failed, so confirm against Civil Code 1798.140 before quoting it). Applicability is a business-size test (revenue, data volume), which a free hobby app may not meet (INFERRED). | Treat as if it applies: notice at collection in-app, purpose limitation, a working delete, no sale or share. Because data never reaches the operator, the operator holds no personal information to disclose, correct or delete. | INFERRED, lawyer to confirm |
| **New York** | New York has no general consumer privacy statute (INFERRED). The Health Information Privacy Act (S929) passed in January 2025 and was **vetoed by the Governor in December 2025**; a revised bill (S9269) was introduced in 2026 and had not been enacted as of the March 2026 article; it does not mention geolocation or step data and would reach them only through its health-status test (VERIFIED, MoFo article). | Nothing to comply with today; the on-device design would meet the vetoed bill's strictest ideas (authorisation, minimisation) anyway. Re-check status before each release, since this moved twice in 12 months. | VERIFIED for status, INFERRED for "no general statute" |
| **GDPR / UK GDPR** | Precise location and activity are personal data; health-adjacent step data may be argued special-category (INFERRED). | Data minimisation, purpose limitation, storage limitation (auto-delete), explicit consent (the opt-in switch with its explanation), portability (export), erasure (delete). With no off-device processing the operator is not a controller of the data in the usual sense (INFERRED; a lawyer should confirm for EU distribution). Do not list EU countries in Play until reviewed if the owner wants to stay conservative. | INFERRED |
| **Evidence and discovery** | A stored trip log can be subpoenaed from the phone owner and could cut against them (for example a drive time against a ticket). | Short default retention; no route lines by default; user can delete anything at any time; never present trip data as legal evidence in the dispute packet generator without a deliberate user choice. | Design choice |

### 8.3 Recommended defaults (the shipping configuration)

All switches off; first enable shows a one-screen explanation with the exact permission asked; local only; trips 90 days; steps 400 days; route lines off and 7 days if enabled; no coordinates in the activity tables; export and delete visible; a "What this stores" screen listing the tables in plain words; no network calls from the feature, enforced by test.

---

## 9. Test plan

### 9.1 Unit and simulated-trace tests (Dart, deterministic seed, no device)

Add a pure `TripSimulator` helper that generates fixes (position, accuracy, Doppler speed, speedAccuracy, timestamp) from a path with injectable noise (white or AR(1)), gaps, teleports and mock flags. Tolerances below are for the pass/fail asserts; they are set tighter than the section 2.6 results so they would catch a regression, and looser than zero so they do not flake.

| # | Case | Input | Expected |
|---|---|---|---|
| T1 | Straight drive, clean | 1,000 m at 13.4 m/s, 1 Hz, no noise | 1,000 m +/- 5 m (0.5%) |
| T2 | Straight drive, white noise | 8,040 m, sigma 5 m, speed noise 0.15 | within +/-1.5% (Doppler path); and the chord-only fallback path within +/-15% and flagged `estimated` |
| T3 | Same, sigma 10 m white | as above | Doppler path within +/-1.5%; fallback flagged `low_confidence` |
| T4 | Drive with curves | 5 km path of 90-degree turns every 200 m, 1 Hz | within +/-2% of path length |
| T5 | Parked 10 min, sigma 5 m | v = 0 plus noise | distance <= 10 m, zero trips created |
| T6 | Parked 10 min, speed field absent, sigma 5 | chord fallback only | distance <= 30 m (the simulated threshold filter gave 197 m to 3,041 m, so this case forces a stricter stationary rule in the fallback, for example require 3 consecutive fixes moving the same way) |
| T7 | Creep: red light cycle | 60 s stop, 20 s move at 5 m/s, repeat 10 times | total = 10 x 100 m +/- 5%; stop periods add <= 1 m each |
| T8 | Teleport | one fix 800 m away for 1 s then back | added distance <= 5 m (rejected by implied-speed rule); `rejected_fixes >= 1` |
| T9 | Low accuracy burst | 15 consecutive fixes at 80 m accuracy inside a drive | burst contributes 0; trip distance within +/-3% of path; quality `gap_bridged` or `full` per gap length |
| T10 | Tunnel 60 s | 800 m straight, no fixes for 60 s (13.4 m/s) | chord bridge adds 804 m +/- 20 m; quality `gap_bridged` |
| T11 | Gap 150 s | same | nothing added during gap; quality `partial` |
| T12 | Garage entry | drive 500 m, fixes stop, then 5 min of accuracy 120 m noise | distance 500 m +/- 15 m; no growth after fixes stop |
| T13 | Mock location | all fixes `isMocked` | nothing recorded; user message |
| T14 | Clock jump back | timestamps non-monotonic | fix dropped, no negative distance, no exception |
| T15 | Walk, Doppler | 2,520 m at 1.4 m/s, sigma 5 AR(1) | within +/-3% |
| T16 | Walk, chord only | same | must be flagged `estimated`; no assertion on size beyond "not shown as steps" |
| T17 | Passenger | Bluetooth car not connected, Record not tapped, IN_VEHICLE only | trip stored as `ride`, vehicle odometer unchanged |
| T18 | Trip end timers | speed 0 for 179 s then 0.3 s later 0 for 181 s | trip ends only after 180 s; a 90-second red light does not split a trip |
| T19 | Min trip | 120 m move | discarded |
| T20 | Midnight split | steps snapshots 23:50 and 00:10, 400 steps | 200/200 +/- 1 step, day marked approximate only if gap > 30 min |

Step logic:

| # | Case | Expected |
|---|---|---|
| S1 | Counter 1000 then 1500 | +500 |
| S2 | Reboot (boot_count changes, value 40) | new baseline, +40 (not -960) |
| S3 | Counter value decreases with same boot_count | treated as reboot, never negative |
| S4 | Sensor missing | explicit "not available" state, no zero |
| S5 | Stride model | height 175 cm unspecified sex: step 0.414 x 175 = 72.5 cm +/- 0.1 cm; user override wins |
| S6 | GPS fallback | 1,000 m / 0.725 = 1,379 steps +/- 1, flagged estimated, never merged with sensor steps for the same window |

Data and privacy tests:

| # | Case | Expected |
|---|---|---|
| P1 | Manifest test (existing) | still passes; new lines contain no all-time location string |
| P2 | Wipe | after `wipeAll`, all five activity tables empty, work cancelled, service stopped; residue check red if a row remains |
| P3 | Export | JSON has no install id, token or coordinates (unless route lines on); cache copy removed by wipe |
| P4 | Canary | a plate canary and a coordinate canary fed through trip creation never appear in logs, crash log, export (when route lines off) or any network call |
| P5 | Network | the feature makes zero requests (existing runtime host allowlist test extended) |
| P6 | Migration | v1 DB with sessions and vault upgrades to v2 with rows intact |
| P7 | Foreground gate | a background lifecycle state with no active service reads no GPS |
| P8 | Retention | trips older than 90 days pruned; odometer totals preserved |

### 9.2 Replay harness (also unit-level)

Record nothing from users. Use public GPX-style synthetic traces (a script in `tools/` that emits fixes), including a Bronx grid route with canyon-like noise bursts. Assert the same tolerances. Keep the generator seed in the test name so a failure is reproducible.

### 9.3 Field-test protocol (owner can run it; extends `research/FIELD_TEST_KIT.md`)

Safety: same rules as the kit (a passenger operates the phone; never touch it while driving). All results go in a table; send the table, not the traces.

| # | Test | How | Pass |
|---|---|---|---|
| F1 | Known-length drive, open sky | Pick a route of known length (a single long road segment measured on a route planner, 5 to 10 miles). Phone on a dashboard mount, screen off, Record on. Note the planner distance and the car's trip meter (reset at start). | App within +/-2% of the planner distance; report the car's own number too (it may differ by a few percent from both). |
| F2 | Known-length drive, urban/elevated | Route including Cross Bronx or Major Deegan and side streets, 5 to 8 miles | App within +/-5%, and biased low if wrong. |
| F3 | Tunnel / garage | Drive into a parking garage, park 10 min, leave | Trip ends or goes `partial`; **no distance added while parked**; trip total within +/-5% of planner for the outside part. |
| F4 | Steps vs counted | Walk 200 steps counted by hand (use a tally) with the phone in a pocket, then in a bag, then in hand; repeat at slow and brisk pace. Then leave the phone in a pocket for a normal hour with the app closed and compare the day's total to a hand-counted 300 steps | Within +/-5% in pocket at normal pace; document the bag and slow-walk misses. **This is the test that proves or kills the "counter keeps counting while no listener is registered" assumption on the owner's phone.** |
| F5 | Reboot | Note steps, reboot, walk 100 steps | Total increases by about 100, not by a huge or negative number. |
| F6 | Classification | Sit in a parked car with engine on, ride a bus for 5 stops, walk 5 minutes, drive 5 minutes. Log what the app labelled | Parked car is never "driving"; the bus is stored as `ride`; walk is walking. Write down every miss. |
| F7 | Battery | One-hour drive recording, screen off, same route as a day without recording; read Settings > Battery usage for the app before and after | Record the percent drop; target under 6% per hour (INFERRED target). Steps alone for 24 h: under 1% attributed to the app. |
| F8 | Foreground-only reality | Close the app, drive 10 minutes, open it | The app says a drive was detected but not recorded; **no distance is shown**; no persistent notification appeared before you tapped anything. |
| F9 | Notification start | Close the app, drive, tap the "Driving? Tap to record" notification | Recording starts only after the tap; the earlier minutes are labelled missing. |
| F10 | Passenger | Ride in a friend's car or taxi for 3 miles | Stored as ride; no vehicle odometer change. |
| F11 | Privacy | Turn on airplane mode for a day; then check Settings > Privacy export and "Delete activity data" | Everything works offline; export file matches the screen; delete leaves empty lists and no crash. |
| F12 | Car odometer (Stage 5 only) | Android Auto or the Desktop Head Unit | The odometer value either appears with a status of success, or the app says the car did not provide it. |

---

## 10. Staged build plan with sizes

Sizes: XS under half a day, S 1 to 2 days, M 3 to 5 days, L 1 to 2 weeks (one engineer who knows the repo; each stage ends with analyzer clean, tests green, and a device note, since nothing in this app has run on a phone yet, MASTERFILE L1).

| Stage | Contents | Size | Exit gate |
|---|---|---|---|
| **0. Foundations** | Second encrypted DB or `onUpgrade` v2 plus migration test; add tables to `DataWiper` residue check and export; extend `NavFix` with timestamp, speedAccuracy, isMocked (or tap the stream upstream); `TripSimulator` test helper; privacy policy section draft; add "activity" to the canary and network tests | M | P1 to P8 green; T-suite scaffolding compiles |
| **1. Steps v1** | Kotlin `StepSnapshot` channel, WorkManager task, `act_steps_day`, reboot handling, stride model with override and Calibrate, Settings switch, Today view | M | S1 to S6, P2, F4, F5 |
| **2. Drive recording** | `TripOdometer` (sections 2.2), Record button inside the Navigation screen first, notification End action, trip table, trips list, quality chips, retention prune, export | L | T1 to T20, P7, F1 to F3, F7, F8 |
| **3. Classification and vehicles** | AR vote, passenger logic, Bluetooth attribution, `act_vehicle` and `act_odo`, per-vehicle card, notification "Driving? Tap to record", "last moved" reminder | M | T17, T18, F6, F9, F10 |
| **4. Optional accuracy** | Recording API step source with fallback; offline map-match on trip end; only if F1/F2 or F4 miss their targets | L | re-run F1, F2, F4 |
| **5. Optional car odometer** | `CAR_MILEAGE` permission, Car App `addMileageListener`, per-vehicle "from your car" reading | S to M | F12 |
| **6. Optional, owner decision** | Health Connect read; anonymous banded aggregates (k >= 5, section 6.5) | L each | lawyer review, Play declaration |

Total for the useful core (Stages 0 to 3): about 3 to 4 weeks. Stage 1 alone gives a shippable, location-free feature in about a week.

---

## 11. Risks and open questions for the owner

1. **Will step counting survive with no listener registered?** Android's guide says counts only while a listener is registered; reality varies by phone. F4 decides between A (snapshots) and B (Recording API). Do not tell users "counts all day" until F4 passes on at least two phones, one of them Samsung (the plugin README flags some Samsung models as unsupported).
2. **Is a standalone "Record this drive" acceptable to Play review?** Declared use case wording and the video are the risk (section 5.4). Fallback: odometer from Navigation only.
3. **Policy honesty:** the draft policy says positions are not stored. This feature stores trip summaries (no coordinates by default). Update the policy and the in-app "What this stores" screen in the same release.
4. **Should the car's passengers matter?** Attribution defaults to excluded unless Bluetooth or Record says it is the user's car. That under-counts, deliberately.
5. **Legal:** one privacy lawyer read before shipping anything that stores location-derived history, and re-check New York's revised health privacy bill status at release time.
6. **Decision needed on aggregates:** recommended answer is "none for this feature".

## 12. Sources

All fetched 2026-12-02 unless noted.

- Android: read step count (TYPE_STEP_COUNTER cumulative since reboot, counts while listener registered, Recording API recommended): developer.android.com/health-and-fitness/guides/basic-fitness-app/read-step-count-data
- Android: Recording API on mobile (LocalRecordingClient, `play-services-fitness:21.2.0`, ACTIVITY_RECOGNITION, 10 days, Google Fit replaced): developer.android.com/health-and-fitness/guides/recording-api
- Android: Health Connect get started (built in on Android 14+, `READ_STEPS`, Play declaration, 30-day read limit): developer.android.com/health-and-fitness/guides/health-connect/develop/get-started
- Android: Restrictions on starting foreground services from the background (while-in-use rule, exemptions, SecurityException on 14+): developer.android.com/develop/background-work/services/fgs/restrictions-bg-start
- Android: Activity Recognition transitions (types, permission, latency varies): developer.android.com/develop/sensors-and-location/location/transitions
- Android: Car Hardware APIs (`addMileageListener`, `com.google.android.gms.permission.CAR_MILEAGE`, API level 3): developer.android.com/training/cars/apps/library/car-hardware-api
- Google Play: Data safety (collect = off device, on-device exemption, location and fitness definitions): support.google.com/googleplay/android-developer/answer/10787469
- Google Play: location permissions policy (foreground preferred, user-initiated foreground services): support.google.com/googleplay/android-developer/answer/9799150
- Google Play: foreground service types declaration (location use cases, video): support.google.com/googleplay/android-developer/answer/13392821
- pub.dev API: pedometer 4.2.0 (2026-02-24), health 14.0.0, geolocator 14.1.2 (2026-10-19); pedometer README (steps since boot, Samsung caveat): pub.dev/packages/pedometer
- PubMed 29460319: validity of trackers and smartphone apps for steps in various walking conditions
- JMIR mHealth 2020;8(6):e17118: accuracy of distance recordings in eight GNSS sports watches
- PMC5948631: step length estimation with height (ratio spread; does not provide the 0.413 constant)
- MoFo, "NYHIPA Returns in 2026" (veto December 2025, revised bill S9269, not enacted as of March 2026): mofo.com/resources/insights/260316-nyhipa-returns-in-2026-revised-bill
- privacy.ca.gov (precise geolocation listed as sensitive personal information; the 1,850 ft radius was not on the page and the statute fetch failed)
- This repo: files listed in section 1; simulation script run in this audit at /tmp/sim/sim.py (not kept in the repo).

Not verified, and so tagged INFERRED above: the 0.413/0.414/0.415 height constants; `Location.getAccuracy` 68% wording (reference fetch returned the index only); `Settings.Global.BOOT_COUNT` behaviour; Activity Recognition delivery with the process dead (consistent with the repo's receiver design, not stated in the docs fetched); the 1,850 ft statutory radius; New York having no general consumer privacy statute; GDPR controller analysis; the 6% per hour battery target; Doppler integration bias on real phones; map-matching gain.
