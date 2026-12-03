# Security Council: Wireless Networking SME review

Scope: defensive review of `research/IDEAS_BEYOND_THE_BOX.md` through the network/radio lens. Nothing was built or run; no tests, no on-device checks. **Mutation testing: not applicable (nothing built), so no scores are given.** Every code claim below was read in `/home/claude/bronx-curbwatch/mobile` today (2026-12-03). Anything not read or reproduced is labelled "could not verify".

## 0. Ground truth: what the app actually talks to (verified by grep of lib/ and android/)

| Host | Where | Client | What leaves the phone |
|---|---|---|---|
| `tiles.openfreemap.org` | `map_basemap.dart`, `main_web.dart`, `MapLibreMap(styleString:)` in `bronx_map_screen.dart:833` | MapLibre native HTTP stack (NOT Dart `http`) | style JSON + tile x/y/z (approx. view area) + IP |
| `data.cityofnewyork.us` | `live_feeds.dart` (closures `i6b5-j7bu`), `nyc_open_data.dart` (closures, plate lookup `nc67-uf89`, 311 `erm2-nwe9`) | Dart `http` | closures: citywide query; plate lookup: plate+state in the query string (HTTPS); 311: request number |
| `api.weather.gov` | `live_feeds.dart` | Dart `http` | fixed borough reference point, not user position. Then it fetches `properties.forecastHourly` taken from the server response via `Uri.parse(hourly)` with no host check |
| `geosearch.planninglabs.nyc` | `geosearch.dart` | Dart `http` | typed address text (<=200 chars) + IP |
| `CURBWATCH_API` (build-time `--dart-define`, empty default) | `curbwatch_api.dart` | Dart `http` | manifest, packs, overrides, delta; optional segment-id pulse; `POST /v1/installs` with a stable `install_id` (see W-8) |
| Hand-off links (opened by the user in another app) | `walk_back.dart` (maps.apple.com, www.google.com), `report_311_sheet.dart`, `tow_pound.dart`, `pay_for_parking.dart`, `reservation_links.dart` (parkwhiz.com) | `url_launcher` | not fetched by the app; some carry lat/lng |

Other facts verified:
- Manifest has `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`, `CHANGE_WIFI_STATE`, `NEARBY_WIFI_DEVICES` (neverForLocation), `BLUETOOTH_CONNECT`. **No NFC permission, no NFC intent-filter, no custom-scheme deep link, no `networkSecurityConfig`.** `targetSdk 36`, so cleartext is blocked by platform default; there is no explicit pin or config.
- No certificate pinning anywhere in `lib/` (no `SecurityContext`, `badCertificateCallback`, or pinning package). Pack integrity does NOT rely on TLS: manifest is Ed25519-verified (`manifest_signature.dart`, key via dart-define) and packs are size+SHA-256 checked in `downloadPack`. Overrides go through the same freshness/serial guard.
- `tools/audit/host_exceptions.txt` (9 lines) lists mostly **backend/build-time** hosts (api.weather.gov server-side, statsapi.mlb.com, data.ny.gov, nyc.gov ETL, S3 GTFS). It does NOT list `data.cityofnewyork.us`, `geosearch.planninglabs.nyc`, `portal.311.nyc.gov`, `play.google.com`, `apps.apple.com`, `www.parknycapp.com`, `www.parkwhiz.com`. So it is not yet the app-side register C1 assumes.
- The Bluetooth auto-park the idea list treats as new **already exists natively**: `BluetoothAclReceiver.kt` (manifest receiver, `exported="false"`, ACL_CONNECTED/DISCONNECTED, filtered to one chosen device address) -> `CarStopNotifier` (high-priority notification, tap opens app, foreground fix) -> `BluetoothAutoPinService`/`AutomationService.onBluetoothEvent`. Needs runtime `BLUETOOTH_CONNECT`.
- Android Auto: `CarConnection(...).type.observe(this)` is in `MainActivity.kt:78`, bound to the activity lifecycle. It therefore fires only while MainActivity is alive; it is not a background trigger. `CurbWatchCarAppService` is a separate service (templates only).
- ML Kit: the Flutter plugin pins `com.google.mlkit:text-recognition:16.0.1` (the **bundled** Latin model; other scripts are `compileOnly`). So OCR needs no model download. Whether the ML Kit SDK still emits telemetry/log traffic through Google Play services: **could not verify** (open item M3 stays open).

## 1. Per-idea findings

### C1 Network ledger and host allow-list: KEEP, CHANGE scope
- **Strongest objection:** an "audited HTTP client" only sees Dart `http`. The single biggest and most location-revealing flow (map tiles) goes through MapLibre's native stack and bypasses any Dart client, so the ledger would show a clean list while the map leaks. Also: ML Kit/Play services, url_launcher hand-offs, and WorkManager isolates are outside it.
- **Second objection:** the app has 6 independent `http.Client()` constructions (`live_feeds`, `nyc_open_data`, `geosearch`, `curbwatch_api`, plus defaults) and the NWS code follows a server-supplied URL, so a static string grep of hosts will miss runtime hosts.
- **Fix:** (1) one `CurbHttp` wrapper (a `http.BaseClient`) that checks `request.url.host` against a const allow-list and logs host/bytes/purpose/time, injected into all four classes through their existing `client:` parameters (they already accept one, so this is a small diff); (2) enforce `https` scheme and reject any `CURBWATCH_API` that is not https (today `_u()` does `Uri.parse('$baseUrl$path')` with no scheme check); (3) NWS: validate `hourly` is `https://api.weather.gov/...` before fetching; (4) list MapLibre tiles in the ledger as a **declared out-of-band entry** (counted from style-load callbacks, not bytes) until C2 lands, and state plainly "tile requests are made by the map engine"; (5) build gate = static test that greps `lib/` for `Uri.https(`/`Uri.parse('http` and `http.Client(` outside the wrapper, plus a manifest test that `INTERNET`-using libs are on a list. (6) Rebuild `host_exceptions.txt` into an app-side register with the missing hosts above.
- **Verified:** hosts and clients above; `client:` injection points exist; no scheme check on baseUrl. **Could not verify:** MapLibre's native request path hooks (MapLibre Native exposes a custom HTTP interceptor on Android in principle; not checked for plugin 0.28.1).

### C2 Offline basemap vs remote tiles.openfreemap.org today: KEEP, DEFER build, CHANGE interim
- **Strongest objection:** the claimed leak is real but it is the **only** place where pan/zoom position continuously leaves the phone (docs Masterfile contract (5) already admits "location stays on device except tile views"). However the offline file is large, blocked on the ODbL decision, and `maplibre_gl` needs an `mbtiles`/`pmtiles` source plus a self-hosted style, glyphs and sprites; a tile file alone shows a blank map. Glyph and sprite fetches are separate network calls that would still hit openfreemap unless bundled.
- **Interim fixes (cheap, no new data):** (a) Settings toggle "Map from the internet" with a clearly worded cost; (b) cap leakage by quantising: do not preload beyond the Bronx bounds (set camera bounds so tiles outside the borough are never requested); (c) show the ledger entry; (d) ask OpenFreeMap (already an open item, CHANGELOG line 199) about self-hosting terms in the same email.
- **Public Wi-Fi view:** an on-path attacker sees SNI `tiles.openfreemap.org` + tile coordinates in request paths only if TLS is broken; with TLS they see host, timing, volume. They cannot alter tiles without a valid cert. Style JSON is fetched remotely, so a compromised/malicious style endpoint could change map appearance; it cannot execute code (MapLibre styles are data), but it can hide or mislabel layers. Offline bundled style removes that.
- **Verified:** style URLs, no offline source in code. **Could not verify:** plugin support for PMTiles on Android in 0.28.1; real tile file size for Bronx (estimates only).

### D1(a) Samsung Routines "Bluetooth disconnect -> open `bronxcurbwatch://park`": DROP as written
- **Strongest objection:** (1) The app already implements this natively and better (`BluetoothAclReceiver`); the routine duplicates it with a more fragile mechanism. (2) The deep link does not exist (no intent-filter, no scheme, no handler found). (3) Samsung's Bluetooth routine condition is "connected to"; I found Samsung community reports that a disconnect trigger is not offered and that behaviour is unreliable; that source was a forum thread (not official docs). The Android Authority walkthrough confirms NFC is an "If" trigger and the "Then" action can open an app or app action, but it does **not** mention opening a URL/deep link. So the specific recipe "disconnect -> open link" is **not supported by anything I could verify**. (4) Even if it fired, a routine-launched activity from background on Android 10+ is subject to background-activity-start limits; Samsung Routines is a privileged system component so it may be exempt, but I could not verify that.
- **Fix:** replace D1(a) with "Use the built-in car-stereo setting (already shipped) + notification". Document the Samsung Routine only as a **manual** "when connected to car, do nothing"/"Do Not Disturb" aid, not as the park trigger. If the owner still wants a Routine, test on the Fold 5 before writing it into the Settings page.
- **Public Wi-Fi view:** none (Bluetooth/local only).
- **Verified:** receiver code, absence of deep link, NFC-as-trigger article. **Could not verify:** disconnect trigger on One UI 8 (Fold 5), Open-link action, locked-screen behaviour. Needs a device test.

### D1(b) NFC tag on dash: CHANGE
- **Two different mechanisms are being conflated.** (i) Samsung "NFC tagged" Routine trigger: needs **no app code**, tag is blank/any NFC tag (per Android Authority), Samsung phones only; action = open app. This works today with zero changes, but it can only *open the app*, not pass a "park" intent. (ii) An NDEF URI tag with an app intent-filter (`NDEF_DISCOVERED`/`VIEW` + scheme): this is new exported surface and works on any Android.
- **Strongest objection to (ii):** any NFC sticker, QR code, web page or other app can fire `bronxcurbwatch://park`. A planted sticker is a nuisance (spurious "Park here?" prompts), not a data leak, as long as the link carries no parameters and only opens a confirm screen.
- **Fix:** accept **no parameters** (never lat/lng/plate from the link); handler only shows "Park here?" and takes the foreground fix after the user taps; rate-limit to one prompt per 60 s; mark intent-filter `android:autoVerify` only if using https App Links (not a custom scheme); add the C7 test. Prefer recipe (i) first, as it needs nothing.
- **Public-Wi-Fi view:** none. NFC is short range; the main risk is cloned/overwritten tags, covered by no-parameters + confirm.
- **Verified:** no NFC code or permission exists. **Could not verify:** locked-screen tag tap behaviour on Fold 5.

### D1(c) Android Auto disconnect: CHANGE wording
- Observer is lifecycle-bound to `MainActivity` (see section 0). It is not a background trigger, so "already seen by the car code" overstates it. Fix: either state it fires only while the app is alive, or observe from the car service/process, accepting a new foreground-service question. Wireless Android Auto also uses Wi-Fi Direct/hotspot to the head unit; the car's Wi-Fi is a local P2P link and does not change the app's network exposure, but note that it can leave the phone on cellular/Wi-Fi mixed paths. **Not verified on device.**

### Feeds on hotspot / untrusted networks (applies to NWS, NYC open data, closures, packs)
- **TLS:** all feeds are `https` by construction (`Uri.https`). An on-path attacker on public Wi-Fi can: block, delay, or downgrade to nothing (DoS), see host names (SNI), request timing and size, and (for plate lookup) infer from request length. They cannot read the plate query inside TLS. They **can** serve a captive-portal HTML page that returns 200 with non-JSON.
- **Captive portals:** `nyc_open_data._rows` already rejects "not JSON / not a list" (verified at lines ~42-44). `live_feeds.closures()` does `jsonDecode(r.body) as List` inside a catch-all that returns the last cached closures, so a portal page degrades to stale data **silently** and refreshes `_closuresAt` only on success, which is good. Weather swallows to `clear`, which is the unsafe direction (a blocked feed = "clear weather" routing). **Fix:** weather failure should return `unknown` and the UI should say "weather not checked", not "clear". Also no `Connectivity`/captive-portal detection: add a one-shot probe is NOT recommended (extra host); instead treat non-JSON as "network needs sign-in" and show that text.
- **Integrity without pinning:** packs/manifest/overrides are signed (Ed25519) + hash-checked, so a MITM with a rogue CA still cannot change rules. **Closures and NWS are not signed**, so a rogue-CA attacker could suppress or fake closures/weather; consequence is low (routing hint, not the parking verdict). The plate lookup response is unsigned: a rogue-CA attacker could hide or invent tickets. **Fix:** label plate-lookup results as "from NYC open data over the current network", never use them for the parking verdict.
- **Pinning options (honest view):** pinning to `data.cityofnewyork.us`/`api.weather.gov` (public CAs, rotating certs) is a **drop**: high breakage risk, little gain given signed packs. Reasonable ones: (1) Android `networkSecurityConfig` that disallows cleartext explicitly and trusts only system CAs (no user CAs) for release builds; (2) pin only the **CurbWatch API** if it is self-hosted, using SPKI pin of an intermediate/backup key set (needs the backend decision first). Dart `http` on Android honours `networkSecurityConfig` only for the platform stack; Flutter's Dart `HttpClient` uses its own trust store (system roots) and **does not honour Network Security Config** (known Flutter limitation, I did not re-verify for 2026 Flutter 3.38). So pinning has to be done in Dart (`SecurityContext`) not XML. **Could not verify** against the current Flutter version.
- **DNS leakage:** every hostname in section 0 is looked up in clear unless the phone uses Private DNS. The ledger and the privacy page should say so. The app can detect Private DNS state (`ConnectivityManager`/`LinkProperties.isPrivateDnsActive`) and show a one-line hint; do not try to bypass system DNS with DoH (extra host, breaks enterprise/captive networks).
- **Packs over hotspot:** `downloadPack` has a 10-minute cap and stall timeout (verified). Missing: **metered-network awareness** (no Wi-Fi-only default found). Fix: default packs to unmetered unless the user taps; on a phone hotspot (Fold tethering to a Tab) packs may be tens of MB.

### D2 Quick Settings tile and shortcuts: KEEP. Tile service and shortcuts are local; no network. Same C7 audit as D1.

### A7 Move-by notification: KEEP, no network issue.

### A9 Sign scanner: KEEP/DEFER. Bundled model per section 0 so no network on OCR. Ensure photos never leave: the app has `share_plus` for dispute packets, which is a user action.

### B1, B2 (film permits, events, snow routes, flood maps): CHANGE
- New datasets mean new fetches to `data.cityofnewyork.us` (same host, so no new allow-list entry). **Strongest objection:** if fetched live each time on a hotspot/captive portal the app gets "no permits" = looks like all clear. Absence of data must show "not checked" not "none". Also stale-forever caching without date. Prefer shipping them in the signed pack (build-time ETL, `host_exceptions` already has the ETL pattern) instead of live client queries, so the integrity story is the same as the rest of the rules. Weather feed already follows this unsafe-default pattern (above).
- Keep the NWS call coordinates fixed per borough, as now (verified), and do **not** add per-user-position weather for B2: that would leak position to api.weather.gov.

### C4 Verdict receipts: KEEP, note time source
- Network angle only: receipt timestamps rely on the phone clock; on a captive/untrusted network there is no trusted time source and the app has no NTP. State "device time". Do not add an NTP/Roughtime call (new host).

### C7 Exported-component audit: KEEP (raise priority)
- Verified today's exported surface: `MainActivity` (exported, launcher + Health Connect rationale), `ViewPermissionUsageActivity` alias (permission-guarded), `CurbWatchCarAppService` (exported; required by Car App Library), every receiver `exported=false`. The test should assert exactly that set, and that any new intent-filter on MainActivity carries a reason. Required before D1(b).

### C8 Anonymous contribution design: CHANGE (important, wireless/IP angle)
- **Strongest objection:** the list says "per-epoch random identifiers (never a stable id)", but the shipped code already creates a **stable `install_id`** and exchanges it for an install token (`community_reports_service.dart`, `curbwatch_api.dart:333-339`). IP addresses reach the server on every request regardless of any application-level anonymity: on public Wi-Fi or a CGNAT cellular network the source IP + timing correlates reports to a person, and a k>=5 count does not hide that from the server operator or a network observer. Random delay helps timing correlation only.
- **Fix:** (1) state in the privacy policy that IP is visible to the server and that the server must not log it; (2) batch uploads only on Wi-Fi/charging at randomised times (WorkManager constraints), (3) retire the stable `install_id` for pulses or rotate it per epoch, (4) offer "Use over Wi-Fi only".
- **Verified:** install_id/token code. **Could not verify:** server log policy (backend not reviewed here).

### C10 Fake-location sanity: KEEP. One wireless add: the app already requests `NEARBY_WIFI_DEVICES` and Wi-Fi RTT (LinkNYC anchors). Wi-Fi scan results are spoofable (any AP can claim an SSID); treat LinkNYC anchor use as a **hint only** and cross-check with GPS, never as a sole position source. (I did not review the anchor code itself.)

### D3 Voice, D4 Share, D5 haptics, E1 to E6: no network concern. D4: a share link that embeds lat/lng is personal data; use `geo:` or a maps link only on explicit tap (existing pattern in `walk_back.dart`); warn that Google/Apple maps links reveal the destination to those providers.

### F1 Open curb-data export, F5 health page: no app-side network concern; F5 should be generated in CI, no client fetch.

### F4 311 loop: KEEP. The 311 article URL is hand-off only (verified); `lookup311` sends only the request number (verified).

### F3 Ticket explainer: DROP any live lookup path other than the existing explicit plate-lookup consent. Verified: settings text says plate goes only to `data.cityofnewyork.us`. Keep the plate out of logs and ledger payload (ledger must show host and size only, never the query string, because the query string contains the plate; **this is a ledger design requirement**).

### Section 8, bet 4 "Car as a sensor" and bet 5 "shared privacy ledger": DEFER. Bet 4 adds a live uplink from the car context; do not build without the C8 IP fix. Bet 5 is fine since both apps' ledgers are local.

## 2. Missing ideas in the wireless/connectivity area (add to the list)

| ID | Idea | Why |
|---|---|---|
| W1 | **Wi-Fi-only / metered-aware downloads**: packs, deltas and future ETL data default to unmetered; hotspot-tethered tablets count as metered | Fold/Tab tethering is likely; no such guard found |
| W2 | **Weather "not checked" state** instead of silent `clear` | Unsafe default found in `live_feeds.weather` |
| W3 | **HTTPS-only + NWS host validation** in one wrapper | `CURBWATCH_API` not scheme-checked; `forecastHourly` URL followed blindly |
| W4 | **Network Security Config**: `cleartextTrafficPermitted=false`, system CAs only (release) | None exists; belt and braces for plugins (MapLibre/native stack) |
| W5 | **Captive-portal friendly errors**: non-JSON/HTML response -> "this Wi-Fi needs sign-in" | Currently surfaces as generic failure or stale data |
| W6 | **Private DNS hint** in the privacy section | DNS reveals every host |
| W7 | **Tile-leak limiter**: camera bounds to the borough, no prefetch outside; optional "offline-only map" mode that draws only the app's own curb layer on a blank/background | Cheap partial answer until C2 |
| W8 | **Retire/rotate stable `install_id`** (see C8) | Contradicts the stated anonymity design |
| W9 | **ML Kit network check**: run the app with a proxy/VPN-based egress log (e.g. a local test device with `adb` + tcpdump or Android Private DNS logging) and record whether OCR contacts any host | Closes open item M3 |
| W10 | **Bluetooth device identity handling**: MAC address of the car stereo is stored in SharedPreferences (`curbwatch_bt`) and wiped by "Delete all my data" (verified `wipe`); also hold it under the same encrypted store or hash it (a stored MAC is a persistent identifier) | Low severity, easy |
| W11 | **Wi-Fi anchor spoofing guard** for LinkNYC RTT/SSID use | any AP can name itself |
| W12 | **Offline-first "airplane mode" test in CI**: with all hosts blocked the verdict screen still renders from bundled data | Proves the "fully usable offline" claim in curbwatch_api |

## 3. Top findings (ranked)

1. Ledger (C1) cannot see MapLibre tile traffic; the biggest leak would be invisible. Needs a declared out-of-band entry and, long term, C2.
2. D1(a) "Routines: Bluetooth disconnect -> open deep link" is unverified and redundant: the app already has a native ACL receiver, no deep link exists, and Samsung's Bluetooth condition appears to be connect-only.
3. D1(b) NFC: the Samsung NFC trigger needs no code (works now, but only opens the app); the NDEF-link variant adds exported surface and must be parameterless with a confirm step.
4. Unsafe defaults on bad networks: weather failure = "clear"; NWS follows a server-supplied URL without host check; `CURBWATCH_API` has no https enforcement; plate/closure/weather responses are unsigned (only packs/manifest/overrides are signed).
5. C8's "no stable id" is already contradicted by the install_id/token flow, and source IP defeats k-anonymity against the operator and on-path observers.

## 4. Verified vs not verified (summary)

Verified by reading code: all hosts and clients, manifest permissions and components, absence of NFC/deep link/pinning/network security config, BluetoothAclReceiver and CarStopNotifier behaviour, CarConnection lifecycle binding, signature/hash checks on packs, ML Kit bundled dependency, install_id flow.
Verified from the web (limited): Samsung NFC "If" trigger exists and can open an app (Android Authority); a Samsung forum thread shows only a "connected to" Bluetooth condition.
Could not verify: Samsung disconnect trigger, open-link action, and locked-screen behaviour on the Fold 5; MapLibre 0.28.1 PMTiles and request-interception support; Flutter 3.38 honouring of Network Security Config; ML Kit telemetry; OpenFreeMap terms; backend logging; anything on a physical device. No mutation testing run (nothing built).
