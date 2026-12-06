# Security Council, Wave A review (5275c1d..working tree incl. 824f885)

Method: read-only code reading. No builds, no tests run, no files edited. No mutation scores exist; none are claimed.
Paths are under `mobile/`.

## Direct answers
- **CONFIRM_PARK spoof: cannot save silently.** `MainActivity` is exported, so any app can send an explicit intent with that action. That only sets `pendingConfirmPark` (MainActivity.kt:41-46). `confirm_park_listener.dart:465` calls `onSave` only when the dialog returns `true`, which only the Save button returns. Tapping outside the dialog returns null. Residual risk is in F8.
- **Gate leaks before auth: none found.** The child is not built until `_p.isOpen` (vault_gate.dart:315), so there is no route-transition flash. `ReceiptVaultScreen` wraps itself in `SecureScreen` (FLAG_SECURE, receipt_vault_screen.dart:157), so its recents thumbnail is blank. The gate's own lock page shows no data.
- **Lock bypass: yes.** See F1, F2 and F3.

## Findings

**F1 HIGH. "Export my data" bypasses the vault lock.** `privacy_section.dart:144-163` builds and shares the whole vault (plates, OCR text, decrypted photos, parking history) with no `DeviceAuth` check. The switch text promises a prompt "before opening the vault" (privacy_section.dart:219-222).
- Scenario: someone holding the unlocked phone taps Settings > Privacy > Export and shares the zip with themselves.
- Fix: require `authenticate()` in `_export` when `vault_lock_enabled == '1'`. Do the same for any future bulk read.

**F2 HIGH. Relock does not close routes above the gate.** `VaultGate` only swaps its own page for the lock page (vault_gate.dart:284-287, 315). The vault pushes `Sr311TrackerScreen` (receipt_vault_screen.dart:164) and opens sheets and dialogs from it (lines 137, 246, 271 photo dialog, 286, 391, 478, 512). Those routes sit above the gate in the navigator, so they stay visible.
- Scenario: open the vault, open a spot-photo dialog, leave the app for more than 60 s and return. The system prompt appears over the still-visible photo. Cancel it and the content is still there.
- Fix: on relock call `Navigator.of(context).popUntil((r) => r == ModalRoute.of(context))`. Or give the gate its own nested `Navigator`.

**F3 MEDIUM. Spot photos show on the map with no lock and no FLAG_SECURE.** `bronx_map_screen.dart:193` loads `VaultKind.spotPhoto` entries. The parked-card thumbnail (line 1403) and the enlarged dialog (279) decrypt them via `SecureImage`. `SecureScreen` is not applied to the map. A screenshot or the recents thumbnail captures the photo while the lock is on. `find_car_screen.dart:61` also reads the garage note from the same vault entry, ungated (low).
- Fix: when the lock is on, show a placeholder until the gate is passed. Apply `SecureScreen` while a photo is on screen.

**F4 MEDIUM. The week strip and "park until" can read "clear" when the map says "unsure".**
- `curb_planner_card.dart:88-92` ignores `CurbVerdict.uncertainty`. `WeekStrip.stateOf` (stay_planner.dart:60) treats every `allowed` as ok.
- Scenario: a curb with no sign data (`noSignData`), an old pack, unreadable signs or an unconfirmed side. `verdict_hero.dart:30` shows an "unsure" message, but the card says "You can stay until 8 am" and the strip says "clear all day" for 7 days.
- Fix: map `allowed` with `uncertainty != null` to a fourth strip state, "unknown". Append the reason to the verdict line.

**F5 MEDIUM. The strip's current hour and every on-the-hour window start are more lenient than the map.**
- (a) The first slot is evaluated at the floored hour, not now (stay_planner.dart:86). Example: ASP runs 8:00-9:30 and it is 8:40. The map says blocked. The strip's 8:00 slot is inside the 5-minute grace, so it says caution.
- (b) Grace (rule_evaluator.dart:455-470) turns a rule that starts exactly on the slot hour into a soft finding. A slot "park at 8:00 for 60 minutes" therefore shows caution, not blocked, although you would be ticketed at 8:05. The same applies to `stay:` on park-until when `now` is inside the grace.
- Fix: evaluate the first slot at `max(t, startWall)`. Skip grace when the stay or horizon extends past the grace end (`horizon > graceMinutes`).

**F6 MEDIUM. Park-until and the strip ignore the user's mission.** `_evalInput` uses the session mission. `_binds` (rule_evaluator.dart:272-290) drops ASP and no-parking for `activeLoading` and `quickDropOff`, and drops meters for `quickDropOff`.
- Scenario: mission is drop-off and the user picks "Tomorrow 6 pm". The card says "You can stay" through an ASP window.
- Fix: evaluate the planner and strip with `Mission.parkUnattended`. Add `mission` to the `_evalInput` override.

**F7 LOW-MEDIUM. The strip drops active weather flags for any hour after the first.** `overrides.viewAt(t)` sets snow, flood and TFR to false (session_controller.dart:653, override_state.dart `viewAt`). During a multi-day snow emergency the map is amber now and the strip is green tomorrow. The footnote discloses this (curb_planner_card.dart:148), but the strip is still more permissive than the map.
- Fix: carry `snowAlert` and `floodWarning` into slots for 24 h, or show a banner on the strip while an alert is active.

**F8 LOW. The CONFIRM_PARK prompt can be triggered by any app, and the flag never expires.** Any app can raise "Save where you parked?" at will. The prompt is repeatable, spoofable (tapjacking or overlay), and a stray Save writes a false parking record. `pendingConfirmPark` has no timestamp (MainActivity.kt:39).
- Fix: expire the flag after about 30 s. Check `intent.flags` and `callingPackage` where available. Prefer a PendingIntent with a per-install nonce for the tile.

**F9 LOW. The vault gate fails open on a plugin error.** `LocalAuthDeviceAuth.availability` maps any exception to `unsupported` (vault_gate.dart:185-188). The gate then shows "Turn off vault lock" (lines 336-344) with no auth, and `_setLock(false)` also skips auth (privacy_section.dart:117-121).
- Fix: allow the unauthenticated turn-off only for `noScreenLock`. For `unsupported`, offer retry.

**F10 LOW. The relock timer uses `DateTime.now`** (vault_gate.dart:258). Setting the clock backward keeps the vault open. Use a monotonic `Stopwatch`.

**F11 LOW. LedgerClient.**
- The host check is correct. Dart's `Uri` lowercases the host, userinfo is not part of `host`, non-ASCII or IDN hosts and a trailing dot miss the allow-list, and non-https is blocked (network_ledger.dart:104-109). Every redirect hop goes back through `send` (line 122).
- **Port is not checked.** `https://data.cityofnewyork.us:8443/` passes (low).
- **307/308 on a POST resends with no body.** The new `http.Request` is built without it (lines 119-121). This is a correctness bug.
- **Headers are copied across redirect hops**, including to a different declared host (low).
- **Cancelled requests are not logged.** `finish` runs only from `handleDone` or `handleError` (lines 132-145). A body read cancelled by `.timeout()` leaves no entry, so the ledger under-reports.
- Fix: check the port, rebuild the body on 307/308, strip auth-like headers on a cross-host hop, and record in `onCancel`.

## Not verified
- Nothing was run on a device. No DST day (spring-forward nonexistent 2:00, fall-back 1:00) was exercised in the strip or `stayUntil`.
- Whether `local_auth` 3.x counts its prompt as `paused`.
- MapLibre native fetches are outside the ledger. I did not check which hosts the OpenFreeMap style JSON references.
- `share_plus` and `url_launcher` open no sockets here. `url_launcher` is gated by `isSafeLink`.
- `data_wipe` handling of `vault_lock_enabled`. Whether the ASP holiday calendar matches the map for each holiday. The meter `maxStay` against a long stay (meter findings are always soft, so no wrongly hard result was found).
- A race in `_pick` (curb_planner_card.dart:35-59): two quick taps can pair an older result with the newer "until" label (low, unverified).
