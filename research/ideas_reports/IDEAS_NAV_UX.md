# Bronx CurbWatch: navigation UX and engine audit (read-only)

Date 2026-12-02. Nothing in the repo was edited. Everything below was read in code or measured on the shipped assets unless marked "unverified".
Paths are relative to `/home/claude/bronx-curbwatch/mobile/lib` unless they start with `tools/`, `assets/` or `docs/`.
Short names: `router.dart` = `core/nav/router.dart`, `nav_session.dart` = `core/nav/nav_session.dart`, `nav_controller.dart` = `features/nav/nav_controller.dart`, `nav_screen.dart` = `features/nav/nav_screen.dart`.

## 0. What I measured (so the ideas rest on facts)

I parsed `mobile/assets/nav/nyc_roads.cwg` (CWG1) with a throwaway script in /tmp (not in the repo) and queried the live DOT feed.

| Fact | Value | Why it matters |
|---|---|---|
| Graph size | 107,675 segments, 161,728 directed edges, 67,581 nodes, 322,777 vertices | Each `route()` allocates 3 typed arrays of 161,728 entries (router.dart:100-102) |
| Posted speed histogram | 25 mph on 96,327 of 107,675 segments (89%); 20 mph on 2,036; 30 on 3,724; 35 on 1,048; 40 on 750; 45 on 621; 50 on 3,140; max is 50 | Posted speed barely separates local streets from avenues. The router's choices are mostly driven by length, turn costs and borough-wide factors. The heuristic's 70 mph assumption (router.dart:74) is 40% above the real maximum |
| Guessed speeds | 7.6% of segments; lanes unknown (0) on 1.5% | Speed-limit sign is hidden on guessed ones (good) |
| Road types | rw1 street 98,117; rw2 highway 4,010; rw9 ramp 3,446; rw3 bridge 1,985; rw4 tunnel 117 | |
| Tunnels | Only Hugh L Carey (Manhattan 57, Brooklyn 6), Queens Midtown (Queens 22, Manhattan 20), Lincoln (12). **Zero tunnel segments in the Bronx** | Tunnel dead reckoning matters citywide, not in the Bronx. Covered or deck highway stretches (Cross Bronx under buildings, FDR under Carl Schurz, etc.) are NOT tagged rw4 |
| Divided highways | Carriageways are separate one-way segments: Cross Bronx 537 of 543 segments one-way; Major Deegan 309 of 313; Bronx River Pkwy 140 of 140 | Good. Heading is a strong discriminator on highways |
| Service roads | Names like `N  SERVICE RD`, `MAJOR DEEGAN EP SR`; Cross Bronx has 58 rw1 (street-class) segments at 25 mph beside the 50 mph main line | Parallel-road mis-match is real; posted speed (25 vs 50) is a free discriminator |
| Exit numbers in names | 363 ramp names carry `ET n` (e.g. `CROSS BRONX EXPWY EB ET 2`, `HENRY HUDSON PARKWAY ET 12 NB`) | "Take exit 2" is extractable offline |
| Bronx street segment mean length | 100.7 m | One LION segment is about one block. Block-count phrasing is feasible |
| DOT traffic speeds (i4gi-tjb9) | Verified live: columns `speed, travel_time, status, data_as_of, link_id, link_points, encoded_poly_line, borough, link_name`; last reading 2026-12-02 07:13; distinct links reporting since 06:00: Bronx 24, Brooklyn 12, Manhattan 26, Queens 37, Staten Island 26 | Link geometry is published, so per-link matching to LION is possible. Today only a borough aggregate is used (`tools/nav/build_speed_profile.py`). Bronx coverage is thin (24 links), as the code already admits |
| Speed profile asset | Window 2026-11-02 to 2026-11-23 (3 weeks, 755,382 readings), 7x24 cells per borough, Bronx Monday peaks 1.535 at 08:00 and 1.525 at 17:00 | 3 weeks gives about 3 samples per cell; holidays and seasons absent |
| NYC signal locations | No open NYC signal-location layer found. The NYSDOT Traffic Control Device Inventory explicitly excludes the five boroughs (data.ny.gov page, fetched). NYC DOT publishes partial signal-feature sets (accessible pedestrian signals, leading pedestrian intervals, Barnes Dance, VZV signal retiming) | "At the light" cues cannot be complete from city data. OSM `highway=traffic_signals` is complete-ish but ODbL (owner decision still open per MASTERFILE section 35) |
| Android Auto navigation | Fetched developer.android.com/training/cars/apps/navigation: category `androidx.car.app.category.NAVIGATION`, permission `androidx.car.app.NAVIGATION_TEMPLATES`, `NavigationManager.navigationStarted/navigationEnded/updateTrip`, `onStopNavigation`, `onAutoDriveEnabled` required before Play submission (`adb shell dumpsys activity service <service> AUTO_DRIVE`), audio focus with `USAGE_ASSISTANCE_NAVIGATION_GUIDANCE` + `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`, quality items NF-6 (navigation intents) and NF-9 (cluster) | The repo's Car App service is POI category with `PlaceListMapTemplate` (AndroidManifest.xml:81-87, `auto/CurbWatchCarAppService.kt:13`), not navigation |
| Not on that doc page (unknown to me) | RoutingInfo/lane API details, ActionStrip limits, numeric template quota, step limits, map-surface permission name | Do not design to guessed numbers; read the template reference at build time |

Honest data limits (confirmed against `docs/MASTERFILE.md` section 35 and `research/NAV_TIER_LADDER.md`): no turn restrictions, no lanes, no signals in the graph (road_graph.dart:102). No free city dataset with per-lane arrows was found. Nothing here has run on a device.

---

## 1. Correctness and robustness risks (verified by reading)

Severity: H = wrong behaviour likely in normal use, M = wrong in common edge cases, L = polish. "Fix" is a suggestion only.

**R1 (H). "Start" discards the route the driver previewed, including "Use cheaper route", and starts from a stale origin.**
`nav_controller.dart:481` calls `s.start(plan.origin, plan.dest, ...)`. `NavSession.start` (nav_session.dart:107) runs `router.route(...)` again and never takes the previewed `RoutePlan`. Consequences:
- After `useCheaperRoute()` (nav_controller.dart:398-407) swaps in the no-toll plan, guidance silently recomputes with the saved toll mode (restored at :393), so the toll route comes back.
- `plan.origin` is the snap from preview time; if the driver rolled 100 m before tapping Start, the first fix projects far from the route's start and trips off-route logic.
Fix: `NavSession.start(plan: previewPlan)` (adopt it) and re-snap origin from the latest fix if it moved more than about 30 m; otherwise reroute from the fix.

**R2 (H). Live-feed refresh blocks the route preview and is not negative-cached.**
`nav_controller.dart:352` does `await d.refreshLive(...)` before routing. `closures()` has a 6 s timeout (live_feeds.dart:220, :247) and `weather()` makes two sequential 6 s calls (:267, :271): up to about 18 s of spinner on a black-holed network. A failed closures fetch does not set `_closuresAt` (:248 returns early), so every `choose` and every toll toggle (`setTolls` -> `choose`, nav_controller.dart:425) pays it again. Closures and weather live only in memory, so a cold start offline has none. This undercuts the offline-first promise.
Fix: refresh in the background at Drive-screen open with a short cap (about 2 s), route immediately on stale data, then re-evaluate quietly. Persist last-good closures with a timestamp and show their age.

**R3 (M). Preview waits for a fresh GPS fix every time.** `nav_controller.dart:335` -> `GeolocatorNavPositions.current()` uses `getCurrentPosition` with `timeLimit: 12 s` (nav_screen.dart:39). When `lastFix` is a few seconds old, use it.

**R4 (H for device testing). Route redraw and camera move on every notification, two notifications per fix.**
`NavController.start` wires `session.addListener(notifyListeners)` (:479) and `_onFix` also calls `notifyListeners()` (:503) after `session.onPosition` (which notifies itself). Each notification runs `_onChange` (nav_screen.dart:121-129): `_drawRoute` re-serialises the whole route polyline to GeoJSON and calls `setGeoJsonSource` twice (:131-165), then `moveCamera` un-animated (:176-182). That is O(route vertices) work about twice per fix on the UI isolate: jank, battery, heat. Fix: redraw only when the plan object changes (`identical`), separate "plan changed" from "position changed" notifiers, throttle and animate the camera.

**R5 (M). Heuristic is 2.8x too optimistic for city streets, routing runs on the UI isolate.**
`_maxMps = 31.3` (router.dart:74) vs a real maximum of 22.35 m/s (50 mph) and 11.2 m/s on 89% of segments. A* degrades toward Dijkstra. No `compute`/`Isolate` anywhere in nav (grep). Calls on the UI isolate: preview (nav_controller.dart:354), toll alternative (:383), start (nav_session.dart:107), every reroute (:221). Reroute sets `state = rerouting` and `notice` then computes synchronously (nav_session.dart:215-221), so the "Rerouting" notice cannot paint before the work finishes. Timing is unmeasured (MASTERFILE section 35 already says to measure). Fix: heuristic from the graph's actual max speed (precompute once; admissible while factors are >= 1; the `max(0.2, ...)` clamp at router.dart:79 would break admissibility if any factor below 1 is ever returned). Longer term: engine in a background isolate.

**R6 (H). Position projection ignores heading and can jump forward.**
`_project` (nav_session.dart:237-252) picks the nearest route vertex-segment inside `[hint-3, hint+80]` vertices (about 2.5 km on this graph, 322k verts / 107k segs is about 3 per segment), with no heading test. Forward jumps are unbounded (only backward moves are clamped, :252), so on a hairpin ramp, a loop, a parallel service road later in the route, or a route that doubles back near itself, `alongM` can leap ahead; the `while` at :187 then consumes every skipped step without speaking it. Heading is accepted by `onPosition` but only forwarded to `_reroute` (:175-190).

**R7 (H). Service road vs main line and elevated/underpass confusion.**
Off-route threshold is `max(35 m, 1.5 x accuracy)` (nav_session.dart:175-176); a service road 10-25 m from a 50 mph carriageway is "on route" on the wrong road. The reverse (driver on the main line, route on service road) also never trips. Nothing uses the speed mismatch (GPS 40 mph vs a 25 mph segment).

**R8 (H). Reroute origin snap is direction-blind and penalises highways.**
`graph.snap(lat, lng, maxM: 120)` (nav_session.dart:212) ranks by distance plus 15 m for highways and 30 m for ramps (road_graph.dart:289). A car on the Cross Bronx with 20 m GPS error snaps to the local street beside or beneath it; the router then plans from that street ("Turn right onto ..." on an expressway). The penalty was designed for destinations, not for the vehicle.

**R9 (M). Start direction is a coin flip at low speed.**
The only heading logic is a 60 s penalty when speed > 2 m/s and the first edge is > 100 degrees off (router.dart:128-131, :138). `GeolocatorNavPositions._fix` maps heading < 0 to null (nav_screen.dart:26), which is what you get stopped in NYC traffic. Two-way street, stopped car: "Head out on X" in either direction, then an immediate off-route. Fix: remember the last moving heading (about 60 s), and prefer the direction where the car was last travelling.

**R10 (M). Far-prompt condition uses the wrong leg.**
nav_session.dart:203: `s.legM + (s.alongM - prevAlong) > far`. `s.legM` is the stretch AFTER the manoeuvre. When the approach leg is short (under 350 m, typical Bronx blocks) and the following leg is long, the "In 0.2 miles, turn..." prompt fires right after the previous turn and stacks on the "then ..." line. Intent was almost certainly "approach leg > far".

**R11 (M). ETA is distance-proportional and static.**
`remainingS = plan.timeS * remainingM / totalM` (nav_session.dart:82): no position-dependent congestion, no observed-speed feedback. `when` is one fixed timestamp for every edge (router.dart:79, :98), so a trip that crosses 16:00 to 17:00 is priced entirely at departure hour. `_assemble` also scales the whole time (turn costs included) by `total/fullM` (router.dart:246-248), which is correct only if partial first/last edges are the same speed as the rest.

**R12 (H for trust). ETA baseline is optimistic.**
Free-flow = posted speed (conditions.dart:152-157 multiplies it by factors >= 1, which are "best hour speed / this hour speed" on arterial sensors only, `build_speed_profile.py` docstring). 89% of segments are 25 mph, going straight through a same-name junction costs 0 s, and the other junction penalty is 3 s (router.dart:83-92). A Bronx avenue with 20 signals is priced as continuous 25 mph. I cannot quantify the error without drive data (none exists), but the direction of the bias is certain.

**R13 (M). Closed destination block = "no route".** router.dart:167 exempts only the origin segment from `blocked`. A construction closure on the destination block (common) makes the destination unreachable. Allow the destination segment and mark "last block may be closed; park or walk the last stretch".

**R14 (M). Truck profile is not wired into the nav flow.** No reference to `conditions.vehicle` or `conditions.route(` anywhere in `lib/` outside `conditions.dart`/tests (grep). The controller calls `d.router.route` directly (nav_controller.dart:354, :383) and `NavSession` calls `router.route` (nav_session.dart:107, :221), so the truck fallback ladder, notes and the "never route under known low bridge" guarantee never run in the app.

**R15 (M). No cue at forks between same-named branches.** maneuvers.dart:85 drops slight turns when the street name is unchanged; `bothRamps` straight/slight is also dropped (:78). A fork where both branches share a name (or ramp-to-ramp splits) produces no "keep left/right". On NYC expressways with left exits this is exactly the missing cue.

**R16 (L). Depart step has no cardinal/side cue.** maneuvers.dart:69 builds depart from the street name only ("Head out on X"), no "north", no "on the right side of the street".

**R17 (M). Voice cuts itself off and never ducks audio.** voice_readout.dart:27 does `await t.stop()` before every `speak` (:28): a near prompt truncates a far prompt or a "Rerouting" mid-word; no priority, no queue, no completion wait, no audio-focus/ducking configuration anywhere in the nav voice path. (flutter_tts has Android/iOS audio-category settings; exact method names should be checked in the 4.2.5 README before use: unverified.)

**R18 (M). TalkBack re-announces constantly.** The guidance card is one `Semantics(liveRegion: true)` (nav_screen.dart:494) whose text includes the distance (changes every few metres). Put only the instruction text in a live region; announce distance at thresholds.

**R19 (L). Eye-comfort rule violations.** Pure white `#FFFFFF` ring on the destination dot (nav_screen.dart:198); pure white light high-contrast surface `0xFFFFFFFF` (core/theme/app_theme.dart:90) and a blend toward pure white (:74). The speed-limit sign correctly uses warm off-white `#F1EDE3` (nav_screen.dart:461) and the notification colour is slate blue. Route line `#4C9AFF` is fixed for both basemap styles (nav_screen.dart:195).

**R20 (L). Raw GPS puck and un-matched camera.** `myLocationEnabled: true` (nav_screen.dart:218) draws the raw fix; the camera centres on the raw fix (:180), tilt 0, zoom 16.8 (15.5 above 18 m/s), bearing from raw heading only above 2 m/s. The map-matched position (`alongM`/projection) is never shown, so the puck wanders off the drawn route in canyons.

**R21 (L). Accidental End.** End (72x52) sits beside mute (52x52) in the bottom card (nav_screen.dart:546-548); one tap ends guidance and clears the saved trip (nav_controller.dart:512-523). Add press-and-hold or an undo window.

**R22 (L). Dead code that was meant to ship:** `DeadReckoning` (core/nav/dead_reckoning.dart) and `FixRate` (core/nav/fix_rate.dart) have zero references outside their own files (grep). The position stream is opened once with a fixed `distanceFilter: 3` (foreground_location.dart:28; nav_controller.dart:492), so `FixRate` could not take effect without restarting the stream.

**R23 (L). Time zone and calendar.** `TrafficModel.factor` indexes with device-local `when.weekday` and `when.hour` (conditions.dart:44-47) while the profile is NYC-local; a phone or emulator in another time zone reads the wrong cell. No holiday awareness, and the 3-week window contains no holiday.

**R24 (L). Per-frame cost.** `speedLimitMph` rescans `edgeGeomStart` from 0 each call (nav_session.dart:82-100 region); trivial now, use the maintained index.

---

## 2. Ideas

Format per idea: **ID Name** (effort S/M/L, risk L/M/H, confidence L/M/H). Gain. Hooks. Data. Notes.
Effort: S under 2 days, M about a week, L multi-week or outside review. All data sources are free; none uses plate data or paid services.

### A. NYC-style instructions

**A1 Block-count and cross-street phrasing** (M, M, H)
Gain: New Yorkers navigate by cross streets and blocks: "In three blocks, left on East 181st", "Next left onto Amsterdam", "Second right". Far prompts today say "In 0.3 miles" (350 m minimum, `NavProfile.drive.farM`), which spans 3-4 Bronx blocks (mean 100.7 m).
Hooks: `maneuvers.dart` (count edges between the car and the manoeuvre, only counting real intersections, i.e. nodes with at least 3 undirected neighbours), `NavText.announcement`, `NavStrings` (needs ARB keys in all 7 languages).
Data: the graph. Honest limits: LION splits segments at intersections but also at some mid-block nodes, ramps and service roads distort counts; apply only on rw1 grid streets with a confidence check, otherwise fall back to feet.

**A2 Local names and short forms** (S, L, H)
Gain: "Take the Deegan to the Cross Bronx", "East 149th" not "East 149th Street", "the Concourse" for `GRAND CONC`, "the Bruckner", "the Hutch", "the BQE", "the FDR", "Fordham Road". Faster to hear, sounds local.
Hooks: `street_names.dart` (`speak`), keyed by `StreetNames.key` so spellings collapse. Name keys verified present: `CROSS BRONX EXPY`, `MAJOR DEEGAN`, `BRUCKNER`, `HUTCHINSON`, `GRAND CONC`.
Data: hand-curated table shipped as a small JSON, offline, no licence issue. Toggle "Local names" in Settings (some people want full names). Keep full names on screen, short on voice.

**A3 Exit numbers and "toward" cues** (S, L, H)
Gain: "Take exit 2 toward Webster Avenue" instead of "Take the ramp to Webster Avenue" (maneuvers.dart:86-97).
Hooks: parse `ET n` from ramp names (363 verified), `Maneuvers.build`, `TurnKind.ramp` strings.
Data: LION names already in the asset. Caveat: `ET` appears to mean exit and `EN` entrance from the name patterns seen; confirm against the LION data dictionary before shipping.

**A4 Left/right exit and keep-left/right cues** (M, M, H)
Gain: NYC expressways have left exits and forks that confuse out-of-borough drivers. "Exit on the left", "Keep right to stay on Major Deegan".
Hooks: sign of `turnAngle(eEndBearing[a], eStartBearing[b])` at the fork (already computed in maneuvers.dart:72), fix R15 so same-name forks speak when the chosen branch is the minor one (compare against sibling out-edges at the node: `graph.outEdges[node]`).
Data: geometry only.

**A5 Chained short hops** (S, L, H)
Gain: "Turn left on 181st, then immediately right on Amsterdam" when two manoeuvres are under about 120 m apart. The screen already has `thenLine`; the spoken prompt only chains for the first step (`NavText.departure`).
Hooks: `nav_session._prompts` (:196-205), `NavText`.

**A6 Landmarks: honest tiers** (L, M, L-M)
Gain: "Turn left after the subway entrance", "at the school". "After the deli / at the light" is not buildable from city data: no complete NYC signal layer (see section 0), delis are not a labelled category I could verify.
Tiers: (1) free city sets, ship in a pack: subway entrances (data.ny.gov `i9wp-a4ja`, listed in MASTERFILE 27.2), bus stops (`2ucp-7wg5`), schools/parks/hospitals from the DCP Facilities Database (dataset ID unverified; confirm before planning); (2) OSM POIs and signals after the ODbL owner decision; (3) learn nothing from users (no backend).
Hooks: new pack, `maneuvers.dart` lookup by `geomIndex` radius.
Risk: stale landmark. Always speak the street name too; use the landmark as a secondary cue only.

**A7 Pronunciation table** (S, L, M)
Gain: TTS mangles "Mosholu", "Boscobel", "Tremont", "Kosciuszko", "Throgs Neck", "Pelham". A small respelling table keyed by `StreetNames.key`.
Hooks: `street_names.dart` speak path (voice only).
Notes: effect depends on the phone's TTS engine; test on device; keep on-screen text unchanged.

**A8 Cardinal and side on depart** (S, L, H)
Gain: "Head north on Grand Concourse" (R16). Bearing is already in `eStartBearing`.

### B. Lanes, ramps, bridges, tunnels (honest data)

**B1 Lane guidance: what is possible** (L, H, H that it is blocked)
No verified free lane-use dataset. The graph has total travel lanes only (`RoadSeg.lanes`, `number_travel_lanes`). Do NOT draw lane arrows; fabricated arrows are a safety problem. Substitutes that ARE data-supported: A4 (side of exit), "right lane ends" nowhere. Revisit only if a free per-lane source is found; Android Auto's Step API can carry lanes (not verified in detail), so keep the engine's `NavStep` extensible (a nullable lane list) without filling it.

**B2 Bridge/tunnel/ramp awareness** (S-M, L, H)
Gain: "Entering Queens Midtown Tunnel; GPS may drop", toll reminder before entry, "bridge, stay in your lane" is noise: skip. Use `rwType` 3/4/9 already in the graph.
Hooks: `NavSession` (current edge from `plan.edges` and `_geomHint`, as `speedLimitMph` does), `conditions.tolls`. Only 117 tunnel segments exist, none in the Bronx.

**B3 Learned "can't turn here" blocklist** (M, M, M-H)
Gain: no turn restrictions exist in the data (road_graph.dart:102; the city sets cover about 2% of Bronx segments per the tier ladder). Let the driver tap "Can't turn here" during guidance (or auto-detect: the same manoeuvre fails/gets rerouted around two times). Store (fromEdge, toEdge) on device; apply as a large `EdgeExtraCost` (the typedef already exists, router.dart:16). Includes a one-tap "undo". Over time the app learns the driver's own neighbourhood.
Hooks: `router.dart` `extraCost`, `conditions.dart` (`extraCost` merge), `nav_session._reroute`, a local store under the `nav.` prefix so "Delete all my data" (nav_controller.dart:47-52) wipes it.
Privacy: stays on the phone; no sharing. Risk: wrong blocks from misclicks; expire after 12 months, show a manage list.

**B4 Divided-road crossing sanity** (M, M, L)
The router allows left turns anywhere a node exists, including across medians of divided avenues where the centerline model merges both directions. Unverified how many such cases exist in the Bronx; field test list first (Grand Concourse, Fordham Rd, Webster, Jerome).

### C. Positioning: map matching and dead reckoning

**C1 Heading- and continuity-aware matching (HMM-lite)** (M, M, H)
Gain: fixes R6, R7, R8. Candidates within about 40 m from the grid (`RoadGraph.snap` internals, return k candidates), score = distance + heading difference to `eStartBearing/eEndBearing` + continuity to the previous matched edge + connectivity (next candidate must be reachable in `outEdges`) + hysteresis (stay on the previous edge unless a rival beats it twice). While on route: restrict to the route window and gate by heading; off route: free matching, directed.
Hooks: `nav_session._project` (:237), `road_graph.snap` (:271), `NavSession.onPosition` (heading is already a parameter). Return the matched point for the puck and camera (R20).
Data: graph only.

**C2 Speed-versus-posted discriminator** (S, L, H)
Gain: the free signal for parallel roads: GPS speed 35-45 mph cannot be on a 25 mph service road beside a 50 mph carriageway. Add `abs(gpsMph - seg.mph)` (only when the segment's speed is not guessed, `speedGuessed`) as a weak prior in C1, ignored below 15 mph (traffic).
Hooks: `RoadSeg.mph`, `RoadSeg.speedGuessed`.

**C3 Wire dead reckoning, constrained to the route** (M, M, M)
Gain: tunnels (Carey about 1.7 mi, a few minutes at 30-40 mph; `maxGap` is 60 s, dead_reckoning.dart:5, so the estimate would stop long before the exit), garages, urban canyons.
Design: when no fix arrives for about 2 s while moving (watchdog timer in `NavController`, which owns the stream at :492), advance `alongM` along the plan geometry at the last stable speed (not a straight line on the last heading as `DeadReckoning.at` does, dead_reckoning.dart:21-30), mark "estimated" in the UI, scale `maxGap` by the remaining distance inside rw4 segments, freeze when speed < 1 m/s, and when GPS returns accept a forward jump of up to `v*dt + margin` without triggering reroute. Optional later: IMU via `sensors_plus` (new dependency, needs device test as the MASTERFILE says).
Hooks: `dead_reckoning.dart`, `NavSession.onPosition` (accept synthetic fixes), `nav_controller._onFix`. Note covered non-tunnel stretches are not tagged; detect empirically by fix gaps and store gap locations on device.

**C4 Wire adaptive fix rate** (S-M, L, M)
Gain: battery and heat. `FixRate.forState` exists; the stream is built once with distanceFilter 3. Restart only when the band changes (hysteresis of about 10 s), and prefer an interval-based Android setting alongside the distance filter so stopped cars still refresh speed (otherwise ETA/speed go stale at standstill).
Hooks: `foreground_location.dart:28`, `nav_controller.dart:492`, `fix_rate.dart`.

**C5 Matched puck, look-ahead camera** (S-M, L, H)
Gain: vehicle at the lower third, tilt about 40 degrees, zoom tied to distance to next turn, `animateCamera` with duration = fix interval, bearing from the matched edge (stable) rather than raw heading. Pair with the R4 fix.
Hooks: `nav_screen._followCamera` (:176), `myLocationEnabled` (:218; replace with a drawn puck layer on the matched point).

**C6 Heading memory** (S, L, H): R9 fix. Last moving heading for 60 s, used for the first-edge direction choice and for the arrow while stopped.

### D. Rerouting

**D1 Tiered reroute policy with route stickiness** (M, M, M-H)
Today: 2 consecutive fixes beyond the limit, or one beyond 80 m, triggers a full reroute (nav_session.dart:175-181), throttled to 8 s (:210).
Proposal: (1) soft re-snap when C1 says the driver is on a parallel edge that rejoins the route; (2) "missed turn" detection (passed the manoeuvre point while the lateral error stays small and the next edges leave the route) giving an immediate reroute with a bias to rejoin the old route soon (discount edges of the old route in `EdgeExtraCost`, so the new route avoids wild changes); (3) hard reroute otherwise; (4) cap spoken reroute announcements and do not repeat within 30 s.
Hooks: `nav_session._reroute`, `router.dart` `extraCost`.

**D2 Proactive "faster route found" offer** (M, L, M)
Gain: re-evaluate every 2-3 minutes with fresh time factors and closures (needs R2 fixed so it never blocks); offer, never auto-switch, with hysteresis (save at least max(3 min, 10%)). Voice only if the saving is large. Uses the honest label "estimate".
Hooks: `NavSession` timer, `LiveFeeds`, preview-style card.

**D3 Circling detection near destination** (S-M, L, M)
Within about 400 m of the destination at low speed and repeated direction changes: stop rerouting chatter and offer the parking list / garage (F4). Hooks: `NavSession` arrival logic (:165) and `onArrived` ("Park here?").

### E. ETA realism

**E1 Absolute speeds from the DOT feed, per link** (M, M, M-H)
Gain: replace "relative to best hour" with measured mph per (link group, day of week, hour). Verified feed fields: `speed`, `travel_time`, `link_id`, `encoded_poly_line`, `borough`, `data_as_of`. Match each link polyline to graph segments (geometry within about 15 m plus name), give matched segments their measured profile, keep the borough factor (damped) for the rest.
Hooks: `tools/nav/build_speed_profile.py` (new output format), `TrafficModel` and `RouteConditions.timeFactor` (conditions.dart:152-157), asset `speed_profile.json`.
Notes: Bronx has only 24 reporting links, so most Bronx streets still fall back. Extend the window to 3-6 months (retention beyond the 3 weeks the builder used is unverified; check `min(data_as_of)` per link before relying on it). Exclude `status` codes that mark bad readings (the sample shows speed 0 with status -101). Add a month/holiday factor.
Risk: sensor links are arterials and highways, so the numbers do not represent side streets.

**E2 Intersection delay model, calibrated on the same feed** (M, M, M)
Gain: closes the largest known bias (R12). Delay per node by class from topology: arterial-by-arterial (lanes >= 3 or `widthFt` large or truck route) about 15-25 s average, arterial-by-local about 6-10 s, local-by-local (stop sign) about 3 s; plus a left-turn extra by class. Calibrate the constants offline: for each sensor link, regress observed `travel_time` against length/free-flow plus a count of node classes along the link. Ship as a small table next to the speed profile.
Hooks: `router._turnCost` (router.dart:83-92; today "straight, same street" = 0 and junction = 3 s flat), `TurnCosts`, `build_speed_profile.py`.
Risk: overfitting to 100-ish sensor links; label ETAs honestly until field data exists (`research/FIELD_TEST_KIT.md`). Without signal locations this is an expectation, not a count.

**E3 Time-dependent edge cost** (S-M, L, H)
Pass `departure + g[e]` to `timeFactor` instead of one `when` (router.dart:79, :98); keep first-in-first-out behaviour (a later departure never arrives earlier, true with these factors). Only matters for trips crossing hour boundaries.

**E4 Live ETA correction and a range** (S, L, M-H)
Blend remaining time with the observed speed ratio over the last 1-2 km (EWMA of actual/predicted), update `NavSession.remainingS` (:82); display "12-16 min" when variance is high. On-device only. Log predicted vs actual per trip locally (no upload) to feed the trust layer (M4) and field calibration.

**E5 Soft closures from events and film permits** (M, L, M)
NYC permitted events (`tvpp-9vvx`) and film permits (`tg4x-b46p`) as time-windowed cost multipliers (not hard blocks) so parades, street fairs and shoots reroute around themselves. Listed in MASTERFILE 27.2 as free sources. Hooks: `conditions.dart` (`closedSegs` becomes closures + soft penalties), `live_feeds.dart` second endpoint, same non-blocking fetch as R2.
Honest limit: no free keyless real-time incident feed (crashes, stalled vehicles) was found; do not claim incident awareness.

### F. Parking-aware routing (the app's real edge)

Prerequisite for F1-F4: the graph carries no LION segment id (CWG1 columns in `tools/nav/build_road_graph.py` write_cwg: name index, length, mph, flags, rw type, lanes, truck, width, borough, snow, zip, house ranges, vertices), while the parking packs key on string `segment_id` (`core/models/curb_models.dart:46`). A join is needed: add the id to a CWG1 trailing section (versioned) or match by geometry and name once at pack load.

**F1 Arrive-then-circle cost** (M-L, M, M)
Gain: the preview shows door-to-door honesty: "Drive 14 min, about 6 min to find a legal spot (estimate), walk 3 min: park by 8:52". Expected search time from a simple model: rank candidate blocks within about 400 m by the engine's verdict at the arrival time and `SpotLikelihood.estimate` (spot_likelihood.dart:116), model a block-by-block search with per-block success probability (score/100, damped) and a traversal time from the router between candidate blocks.
Hooks: `core/engine/destination_ranker.dart`, `spot_likelihood.dart`, `core/session/arrival_plan.dart`, `NavController` preview card.
Honesty: `SpotLikelihood.disclaimer` (spot_likelihood.dart:99) says it is not live availability; keep the word "estimate" next to every number, show the range, never say "spot available".

**F2 Drive to where parking is likely, then walk** (M, M, M-H)
Gain: pick the parking target by total time, not by the door: minimise drive + expected search + w x walk (w about 1.5-2). Offer 3 cards: "Closest legal", "Easiest", "Cheapest/meter-free", each with the real walking time.
Replace `WalkEstimate` (straight line x 1.3 at 80 m/min, destination_ranker.dart:9-33) with times from the walking graph and `Router(fixedSpeedMps: walkingMps)` already built (`NavData.walking`, nav_controller.dart:121-127); note it handles one-way-free crossing costs (junction 6 s).
Hooks: `NavController.choose` (candidate generation), `DestinationRanker`, `NavData.loadWalking`.
Risk: wrong sign data; always "check the sign". Staten Island is not walk-connected (MASTERFILE 35).

**F3 Stay-aware spot filter and ASP move-by** (M, L, H)
Gain: user enters stay length ("2 h" or "overnight"); drop or demote spots whose `minutesUntilMoveBy` (a field already in `SpotLikelihoodInput`) is shorter than the stay, and whose meter limit is shorter. Show the leave-by (G2) for the winner.
Hooks: `spot_likelihood.dart` (`minutesUntilMoveBy`), `rule_evaluator.dart`.

**F4 Circling assistant (voice-first)** (L, M-H, M)
Gain: within 300 m of the destination at low speed, propose a loop through the highest-likelihood legal blocks (precomputed from F1 scores, respecting one-ways), speak one short instruction at a time, and say "legal curb on the right" when the current block scores well. No on-screen interaction while moving.
Risk: distraction and encouraging illegal stops; speak only legal candidates and never suggest double parking. Hooks: `NavSession` (parking mode state), `onArrived`, Android Auto `NearbyCurbsMapScreen` later.

**F5 Circle-cost penalties from enforcement data** (S-M, L, M)
Use the app's `StreetRisk` (`peakHours`, `topCodes`: bus lane 5, bus stop 19, double parking 46/47) as a cost on circling blocks: avoid looping through camera-enforced bus-lane blocks during their peak hours. MASTERFILE 27.2 notes the app's ACE list is incomplete (Bx12/19/36/41 only); fix that list first.

**F6 Garage fallback** (M, M, L-M)
When the estimate is "Hard" or the time budget is blown, offer garages. Free source candidates (unverified IDs): NYC DCWP licensed garage/lot lists (locations only; prices are not free). Never show prices from memory.

### G. Multi-stop and "when should I leave"

**G1 Multi-stop errands** (L, M, M)
Gain: 2-8 stops, reorder for time, optional time windows, and "park once, walk the cluster" when stops are within about 300 m of each other (uses F2).
Design: one-to-many search (a variant of `Router.route` that stops after all targets are settled; today each call allocates fresh arrays, router.dart:100-102), nearest-neighbour plus 2-opt over the matrix, then per-stop parking options.
Hooks: `router.dart`, `NavController` (destination list, stage index), `NavSession` (stage advance), saved places (M1).
Risk: UI complexity while driving (plan only when parked); long compute (needs the isolate, R5).

**G2 Leave-by with ASP and moving-car constraints** (S-M, L, H)
Gain: "To be at X by 9:00 with 95% confidence leave at 8:21: drive 24 +/- 6 min, find a spot about 6 min, walk 3". Add the NYC constraints: "Car must move before 8:30 (street cleaning)" => latest leave time and a "move the car" plan (drive to the first legal block after the window, which is the moving-car ritual): compute the window from `rule_evaluator.dart` verdicts, then the best nearby block that is legal after the window, with its walk-back time.
Solve the dependence of traffic on departure time by fixed-point iteration (2-3 router calls using the `when` argument that already exists).
Hooks: `router.dart` (`when`), `core/session/arrival_plan.dart`, `core/notifications/prompt_notifier.dart` (local notification at leave-by, no server), `rule_evaluator.dart`.
Notes: MASTERFILE 26.2 says leave-by text exists (text only); this gives it a real model. Background location is not needed (user sets the trip).

**G3 Depart now vs later chart** (S, L, M)
Router ETA at +0, 15, 30, 45, 60 min. Honest limit: the borough-wide profile shifts all routes about equally, so this mostly shows the rush curve, not route-specific advice until E1/E2 land. Static bars, no animation.

### H. Offline-first, battery, thermal, load

**H1 Offline contract and freshness UI** (S, L, H)
Rule: nothing in the nav path blocks on network (R2). Persist closures, weather and their fetch time; show "closures as of 6:12 AM" in the trust card; test with a fake black-holed HTTP client (the `LiveFeeds` constructor already takes a client). The only network calls in nav are `LiveFeeds` (NYC Open Data closures and NWS weather by a fixed borough point, not the user's position, live_feeds.dart:227-234): keep it that way and say so on the privacy screen.

**H2 Graph load and memory** (M, L, M)
`RoadGraph.fromBytes` parses about 1 million entries in Dart loops (road_graph.dart:140-192), builds `List<List<int>>` for `outEdges` (67,581 lists) and `segEdges` (107,675 lists) (:198-205) and a hash grid (:249-265). Convert adjacency to CSR (`Int32List` offsets + targets), load in an isolate, and measure on the target phone before deciding on borough packs (MASTERFILE 35, rec 2). Confirm which machine/phone is the baseline before any tuning.

**H3 Engine in a background isolate** (L, M, M)
Move graph, router and `NavSession` into an isolate; the UI sends fixes and receives state snapshots. Fixes R5 jank, enables D2 (background re-evaluation) and multi-route preview (L1) without stalling the map. Hooks: `nav_controller.dart` (ports), `nav_session.dart` (pure Dart already, no UI imports).

**H4 Thermal and battery degradation ladder** (S-M, L, M)
Read Android thermal status (platform channel; API 29+ `PowerManager` thermal status) and step down: pause live refresh, lower map frame rate, flat camera (no tilt), slower fix rate (C4), dim UI. On battery-saver, same. `BatteryGuard` only handles the exemption prompt today (battery_guard.dart). Verify the API on device.

**H5 Pocket mode** (S, L, M)
Screen off (the foreground service already holds the stream, foreground_location.dart): voice plus haptic patterns (distinct left and right pulses) and no flashing screen. Fits the eye-comfort rule (no pulsing visuals).

### I. Voice quality and timing

**I1 Priority queue, no self-interruption, ducking** (S-M, L, M-H)
Fix R17: queue with priorities (urgent turn > reroute > info), never `stop()` an in-progress urgent prompt for a lower one, wait for completion, request transient audio focus with ducking (Android: guidance usage and `GAIN_TRANSIENT_MAY_DUCK` per the Android Auto doc above; iOS: duck-others category), route to the car/Bluetooth. Add `priority` to the `speak` callback (nav_session.dart `speak` field) and a `VoiceReadout.speakQueued`.

**I2 Time-to-turn announcements and a crawl mode** (S, L, M-H)
Today near = max(70 m, 9 s of travel) and far = max(350 m, 40 s) (`NavProfile.drive`). At 2 m/s (crawl) 70 m is 35 s early; at 15 m/s the far prompt is 600 m. Use time as the primary driver above 6 m/s, and at crawl speed drop far prompts entirely and say only the next manoeuvre at about 40 m. Add tap-to-repeat (I4). Tune with `research/FIELD_TEST_KIT.md` runs.

**I3 Rate-limit reroute chatter** (S, L, H): cap "Rerouting" to once per 30 s; do not speak the full first instruction twice (nav_session.dart:233 speaks the reroute line every time).

**I4 Repeat and steering-wheel** (S, L, M): tap card or hardware button to repeat the last prompt; Android Auto media button via Car App Library later.

### J. Glanceable UI, glare, night, one-handed, accessibility

**J1 Sun-glare and night palettes without pure white** (S, L, H)
Day palette: warm paper (about `#EFE9DC`) with near-black ink, thick 11-14 dp route casing, maximum luminance contrast, big manoeuvre icon (72 dp or more); night: dim amber/cool-reduced with lower saturation, route line darker than `#4C9AFF`. Choose by computed sun elevation from lat/lng/time (offline formula) with a manual override; ambient light sensor optional. No pulsing, no flashing, no pure `#FFFFFF`/`#000000`.
Hooks: `core/theme/app_theme.dart` (`CurbPalette`, fix :74, :90), `nav_screen.dart` (fix :195-198, `_guidePanels`), `MapBasemap.styleFor`.
Over-speed: tint the limit number amber (static), never flash.

**J2 One-handed layout and accidental-End guard** (S, L, H)
Controls in the bottom thumb zone, minimum 56 dp targets (the app mostly does this), End requires press-and-hold or has a 5 s undo (R21), search entry from saved places and recents first (M1), keyboard only when parked.

**J3 Glance budget** (S, L, M)
Card = icon + distance + street name + chip (exit number or left-exit, A3/A4). Hide the second "then" line unless the next leg is under about 400 m (already so, nav_screen.dart:~503). Replace ellipsis on the street name with auto-shrink to two lines at large text scale, otherwise a long name truncates the one thing that matters.

**J4 TalkBack and haptics** (S, L, H)
R18 fix: instruction in the live region, distance announced at thresholds; haptic turn patterns; audio-only mode.

### K. Android Auto and CarPlay

**K1 Android Auto NAVIGATION category** (L, H, M)
Verified requirements (section 0): category, `NAVIGATION_TEMPLATES` permission, `NavigationTemplate` + trip info, `NavigationManager` lifecycle calls, `onStopNavigation`, `onAutoDriveEnabled` simulation for Play review, ducked guidance audio, NF-6 navigation intents (accept `geo:`/navigation intents so other apps can send destinations) and NF-9 cluster rules.
Current state: POI category, `PlaceListMapTemplate` only. Whether one service may declare POI and NAVIGATION together is not shown on the doc page I read: confirm in the Play documentation before assuming; otherwise plan a second `CarAppService`.
Architecture: the engine lives in Dart, car screens in Kotlin (`auto/AutomotiveState.kt` bridges through a channel); add a Dart-to-native state stream (step, distance, street, ETA, speed limit) and keep the Flutter engine alive under the foreground service. Design the engine's output once as a plain state object so Android Auto, CarPlay and the phone screen render the same data.
Risks: Play manual review (MASTERFILE 35 rec 4: start only after a device-tested build exists), template quotas and map-surface drawing (MapLibre inside a car surface has no ready Flutter path; a Canvas-drawn route line and puck over a blank surface is the realistic first version; unverified feasibility), driver-distraction limits (no keyboard, no long lists).

**K2 Saved places and recents in the car** (S-M, L, M): the car UI must offer destination choice without typing; reuse M1. Hooks: `auto/NearbyCurbsMapScreen.kt` row pattern.

**K3 CarPlay** (L, blocked by policy, L-M)
Needs Apple's maps/navigation entitlement (`com.apple.developer.carplay-maps`) and an Apple developer account, which conflicts with the "no spend" rule (MASTERFILE, "Standing rule: no spend") and is already an owner decision in section 35. Template and lane API specifics were not fetched, so I make no claims beyond that. Do nothing now except keep the engine state object (K1) platform-neutral.

### L. Route preview comparisons

**L1 Four-way compare: Fastest, No-toll, Fewest turns, Parking-friendly (+ Avoid highways)** (M, L-M, H)
Today: fastest vs a no-toll alternative only (`_priceAndAlternative`, nav_controller.dart:372-395). Add profile objects (turn weights via the `Router(turns: ...)` constructor, extra costs via `EdgeExtraCost`, rw-type factors in `timeFactor`):
- Fewest turns: left x4, junction x2.
- Avoid highways: factor on rw2/rw9 (Cross Bronx avoiders).
- Parking-friendly: prefer approach through blocks with better F1 scores, avoid camera bus lanes.
Each card: time (with range), miles, tolls ($, with the table's verified date), turn count, left-turn count, one "why" line (M4). De-duplicate: drop an alternative that overlaps the main route by more than about 80% of edges.
Hooks: `router.dart`, `nav_controller.dart`, `nav_screen._previewPanel`. Do after H3 so 4 routes do not freeze the UI.

**L2 "Minimise left turns" toggle** (S, L, H): the left cost is 12 s + 3 junction (router.dart:48); expose a multiplier. Hooks: `TurnCosts`.

### M. Saved places, sharing, trust layer

**M1 Saved places on device** (S, L, H)
Home, Work, Garage, Car, plus custom. Store the label, lat/lng, the snapped segment and offset (re-snapped after graph updates), and for Garage the entrance side. Keys under the `nav.` prefix so `clearNavPrefs` wipes them (nav_controller.dart:47-52) or in the existing encrypted `core/vault` for sensitivity. Empty-search state shows them; the Car place already exists elsewhere in the app (`chooseAt`, nav_controller.dart:432).
Privacy: nothing leaves the phone. Hooks: `nav_controller.dart`, `nav_screen._searchPanel`, `nav_resume.dart` pattern.

**M2 User-set commute reminders** (S-M, L, H)
Not learned (background location is not allowed until the Play justification, MASTERFILE 26.2): the user pairs two saved places with days and an arrive-by time; a local notification says "Leave by 8:21" using G2. No server.

**M3 Shareable ETA without accounts** (S, L, H for the text version)
What is possible with no backend and no spend: (a) share a text message through the system share sheet (`share_plus` is already a dependency): "Arriving about 3:42 PM at 123 Example St" plus a destination map link, never a live position; (b) re-share on a big ETA change with one tap. A live-tracking link needs a relay server (none; the no-spend rule) or a third-party relay that would see location: do not build. Say so in the UI instead of faking it.

**M4 Trust layer: "Why this route"** (S-M, L, H)
Compute reason codes by comparing the chosen plan to baselines (shortest distance, fastest without conditions, no-toll): "Saves 4 min vs shortest", "Avoids 2 tolls ($14.92)", "Avoids closure on E 149th (until 12/9)", "Rush hour: Bronx arterials about +38%" (from the profile), "Avoids Cross Bronx". Show data freshness: closures time, speed-profile window (2026-11-02 to 2026-11-23), toll rates verified date (`TollTable.verifiedOn`, `ratesEffective`), "ETA estimate, +/- X%". After a reroute: "Rerouted: you passed E 181st; new route +2 min".
Hooks: `RouteConditions.describe` (conditions.dart:357, already produces the one-line summary), `RoutePlan` (add `explain`), `nav_controller.conditionsNote`, preview card. Cheap because the cost components are already separable.

**M5 20 mph zones as alerts** (S, L, M)
2,036 segments carry 20 mph (verified histogram), likely slow zones and school zones; DOT publishes no individual speed-camera locations (MASTERFILE 35). Alert "20 mph zone ahead" from the graph, never "camera ahead".

---

## 3. Ranked top 15

Ranking = (user value x certainty) / effort, with bugs that would embarrass a first device test first.

| # | Item | IDs | Effort | Why now |
|---|---|---|---|---|
| 1 | Start adopts the previewed plan; re-snap stale origin | R1 | S | Silent wrong route (cheaper route is lost). One-day fix |
| 2 | Non-blocking, persisted live feeds | R2, R3, H1 | S | Up to about 18 s spinner on bad network; offline-first promise |
| 3 | Route redraw and notification storm; animated matched camera | R4, C5, R20 | S | Heat, battery and jank on first device run |
| 4 | Tight heuristic now, engine in an isolate next | R5, H3 | S then M | Every reroute and every multi-route feature depends on it |
| 5 | Heading- and continuity-aware map matching with speed-vs-posted prior | C1, C2, R6-R8, C6, R9 | M | BQE/Cross Bronx/service roads and wrong-direction starts |
| 6 | ETA honesty: absolute speeds, intersection delay, live correction, range | E1, E2, E4, E3, R11, R12 | M | Biggest trust gap; free calibration data exists |
| 7 | Trust layer and four-way route compare | M4, L1, L2 | M | Cheap because costs are separable; explains routes |
| 8 | Door-to-door parking: walking-graph walk times, arrive-then-circle, park-then-walk | F1, F2, F5 | M-L | The app's unique edge; needs the segment-id join first |
| 9 | Leave-by with ASP/move-by and moving-car plan | G2, F3 | S-M | High value for NYC drivers, mostly existing pieces |
| 10 | Voice: priority queue, ducking, time-based and block-count phrasing, local names | I1, I2, A1, A2, I3, R10, R17 | S-M | Voice is the main interface; today it self-interrupts |
| 11 | "Can't turn here" learning plus sticky reroute | B3, D1, D2 | M | No turn-restriction data; learns the driver's own streets |
| 12 | Left-exit and keep-left/right cues, exit numbers | A3, A4, R15 | M | The NYC expressway pain point; geometry only |
| 13 | Route-constrained dead reckoning, tunnel-aware | C3, B2, C4, R22 | M | Needed for Carey/Queens Midtown/Lincoln, covered highway stretches |
| 14 | Saved places, commute reminders, text ETA share | M1, M2, M3 | S | On-device, no accounts, quick wins |
| 15 | Glare/night palettes, one-handed guards, TalkBack fix | J1, J2, J4, R18, R19, R21 | S | Eye-comfort rule violations and daily-use safety |

Not in the top 15 because they depend on external review or decisions: Android Auto NAVIGATION (K1, after a device-tested build and a Play review plan), CarPlay (K3, entitlement and spend), landmarks (A6, ODbL decision), multi-stop (G1, after the isolate), lane guidance (B1, no free data).

## 4. Field tests that would settle open questions

1. Time a cold route on the target phone (preview, reroute, 4-route compare) before and after R5; record frame drops during guidance (R4).
2. Drive Cross Bronx, Major Deegan and Grand Concourse service roads with logging on the phone only; count wrong-edge seconds and false reroutes (R6-R8) before and after C1/C2.
3. Drive 10 Bronx routes at different hours; compare predicted and actual to size the intersection delay (E2) and the optimism (R12).
4. Count how many Bronx destinations land on a closed block in the closure feed (R13).
5. Hold GPS-denied runs (Carey, Queens Midtown, a garage) to validate C3's time limit.

## 5. Notes for the main session (not repo edits)

- Facts learned from memory and used here: Chris's NYC/Bronx focus and the project's eye-comfort and no-spend rules appear in the task and MASTERFILE; nothing from memory beyond that was needed.
- Per the stored preference that recommendations go into the canonical docs and that a PDF accompanies document deliverables, this file is Markdown only; no PDF was produced and the canonical MASTERFILE/CHANGELOG were not touched (read-only audit).
- Scratch script used for asset measurements: `/tmp/audit/cwg.py` (outside the repo).
