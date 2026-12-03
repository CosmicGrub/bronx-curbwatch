# Bronx CurbWatch: modern navigation UX and routing intelligence (read-only audit)

Date 2026-12-02. Team: navigation UX + routing intelligence. Nothing in the repo was edited; nothing has run on a phone or in a car.
Paths are relative to `/home/claude/bronx-curbwatch/mobile/lib` unless they start with `tools/`, `assets/`, `android/` or `research/`.

Read first (and not repeated here): `core/nav/{router,maneuvers,nav_session,nav_strings,conditions,tolls}.dart`, `features/nav/*.dart`, `research/NAV_TIER_LADDER.md`, `research/NYC_EXPERT_IDEAS.md`, `research/ideas_reports/IDEAS_NAV_UX.md` (called "PRIOR" below; its ids R1-R24, A1-A8, B1-B4, C1-C6, D1-D3, E1-E5, F1-F6, G1-G3, H1-H5, I1-I4, J1-J4, K1-K3, L1-L2, M1-M5 are cited as overlaps; NYC_EXPERT items are cited as "NYE #n").

Legend. VERIFIED = read in code, measured on a shipped asset, or fetched from a primary source this session (source named). INFERRED = reasoned from verified facts or general knowledge, not confirmed here. UNVERIFIED = a claim I could not confirm and the design must not depend on it. Effort S (under 2 days), M (about a week), L (multi-week or outside review). Risk is the chance the idea misleads a driver or wastes the work.

---

## 0. New verified facts this audit adds (beyond PRIOR section 0)

| # | Fact | Source / how verified (2026-12-02) | Consequence |
|---|---|---|---|
| V1 | The Car App Library defines 50 `Maneuver.TYPE_*` constants, including `KEEP_LEFT/RIGHT`, `FORK_LEFT/RIGHT`, `MERGE_LEFT/RIGHT/SIDE_UNSPECIFIED`, `ON_RAMP_*` and `OFF_RAMP_*` (slight/normal/sharp, left/right), `ROUNDABOUT_ENTER_AND_EXIT_CW/CCW` (with exit number or with angle 1-360), `DESTINATION_LEFT/RIGHT/STRAIGHT`, `NAME_CHANGE`, `STRAIGHT`, `FERRY_*`. | AOSP `Maneuver.java` (android.googlesource.com, androidx-main), decoded | Our `TurnKind` (11 values) cannot express fork, keep, merge, off-ramp or arrival side. The engine needs those kinds before the car screen is worth building (N02, N03, N06, N18). |
| V2 | `LaneDirection` has 10 shapes plus `isRecommended`; `SHAPE_UNKNOWN` means "no lane information should be shown". No maximum lane count is documented. | AOSP `LaneDirection.java` | With no lane data we send no `Lane` objects. Do not synthesise lanes. |
| V3 | Navigation category: manifest category `androidx.car.app.category.NAVIGATION`, permission `androidx.car.app.NAVIGATION_TEMPLATES`; `NavigationTemplate` and the deprecated `PlaceListNavigationTemplate`, `RoutePreviewNavigationTemplate`, `MapTemplate` are for NAVIGATION apps only; `MapWithContentTemplate` is the Car API 7 replacement. `NavigationManager.navigationStarted / updateTrip / navigationEnded`, `onStopNavigation`, `Trip.Builder.setLoading(true)` for recalculation. | developer.android.com/training/cars/apps/navigation | Matches PRIOR K1; adds the loading-state and `onStopNavigation` duties. |
| V4 | Template stack: at most 5 templates per task; a refresh of the same template type does not count; `NavigationTemplate` is a permitted final template and resets the quota. | developer.android.com/training/cars/apps/library/template-restrictions | Search to preview to guidance fits in the budget; guidance can refresh forever as long as the type stays `NavigationTemplate`. |
| V5 | Quality criteria for NAVIGATION: NF-1 turn-by-turn; NF-2 only map content on the surface, text TBT, lane guidance and ETA must be in template components, speed limit and obstructions may be drawn in the map "safe area"; NF-3 TBT navigation notifications; NF-4 next-turn info to the cluster; NF-5 no guidance while another nav app guides; NF-6 handle navigation intents; NF-7 a "test drive" mode that simulates driving; NF-9 cluster shows map tiles only; DD-1 navigation audio channel only for nav instructions; VC-1 Gemini/Assistant voice commands; MR-1 draw light or dark map when instructed; SA-1 no animated elements; VD-1 contrast. NF-8 was removed Dec 2024. | developer.android.com/docs/quality-guidelines/car-app-quality | These are the Play review gates. The app meets none of NF-3, NF-4, NF-6, NF-7, VC-1 today (INFERRED from the manifest and `auto/` sources: POI category only, one `PlaceListMapTemplate` screen). |
| V6 | Audio for guidance: audio focus request with `USAGE_ASSISTANCE_NAVIGATION_GUIDANCE` and `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`. Test drive: implement `NavigationManagerCallback.onAutoDriveEnabled`; test with `adb shell dumpsys activity service <CarAppService> AUTO_DRIVE`. | same page | `VoiceReadout` already calls `setAudioAttributesForNavigation()` (voice_readout.dart, VERIFIED) but never requests/abandons focus around each prompt; the car path needs its own focus handling. |
| V7 | The public NYC centerline `inkn-q76z` (110,617 drivable rows today) exposes these columns: `status`, `rwjurisdiction`, `accessible`, `fire_lane`, `special_disaster`, `seglocstatus`, `avgtravtime`, `segment_type`, `segment_type_value`, `fcc`, `nominaldir`, `modified_date`, `created_date`, `joinid`, `bphys_id`, `carto_display_level`, plus the ones we already fetch. Live counts for drivable rows: `seglocstatus` blank 86,789, `X` 21,687, `I` (dead-end segment per DCP LION metadata) 1,491, `H` 526; `rwjurisdiction` 3 = 4,238 and 5 = 37 (meaning not found); `status` 2 = 110,579, 4 = 6, 5 = 32; `segment_type`, `fire_lane`, `special_disaster`, `nominaldir` and `avgtravtime` are empty on every drivable row. | Socrata metadata and group-by queries against `data.cityofnewyork.us/api/views/inkn-q76z.json` and `/resource/inkn-q76z.json`; DCP `lion_metadata.pdf` for code meanings | `tools/nav/fetch_centerline.py` FIELDS does not request `seglocstatus`, `status`, `modified_date`, `rwjurisdiction`. The dead-end flag is free and unused (N16). The LION FeatureTyp (code 6 = private street, 5 = paper street) and SegmentTyp are in DCP's full LION, NOT in the Socrata layer (`feature_typ` and `segment_typ` return no-such-column), so private streets cannot be identified from this free API. |
| V8 | Ramp and exit names are not uniform. Bronx names: `ET` followed by a number is sometimes an exit number (`MAJOR DEEGAN EXPWY NB ET 2`, `HUTCHINSON RIVER PKWY ET 19 N NB`), sometimes a letter-suffixed or compound exit (`CROSS BRONX EXPWY ET 1D-1C WB`, `CROSS BRONX EP ET 1 D-C-B WB`, `BRUCKNER EXPRESSWAY ET 6 A WB`), and sometimes a destination street (`RFK BRDG ET 125 STREET 2 AVE`). `EN` is an entrance named for the street it comes from or goes to (`CROSS BRONX EXPWY NB EN 3 AVE`, `HUTCHINSON RVR PY NB EN BRUCKNER`, `HENRY HUDSON PY SB EN W 254 ST`, `MDE SOUTHBOUND EN EXTERIOR ST`). A third form, `EXIT 8B`, `EXIT 54`, appears 39 times. Citywide: ET 1,120 ramps (rw 9) plus 56 elsewhere; EN 866 ramps plus 96 elsewhere. | Parsed `assets/nav/nyc_roads.cwg` with the PRIOR scratch parser (`/tmp/audit/cwg.py`, outside the repo) | PRIOR A3 ("parse `ET n`") would say "take exit 125" for the RFK ramp and "exit 7" for `ET 7 N`. The parse needs a grammar and a curated table (N03). |
| V9 | Bronx traffic circles named in the data: 9 names containing `CIR`/`CIRCLE` (Hugh J Grant Cir 15 segments, Bartow Cir 6, Orchard Beach Cir 6, Pythian, Alumnae, Sunset, Beacon, Surf). No `ROTARY`. | same parse | Roundabout phrasing is a handful of places, not a core feature (N07). |
| V10 | Router bearings already use the first/last ~20 m of an edge (`road_graph.dart _edgeBearing`), not just two vertices. 19.4% of nodes have exactly one outgoing edge; 69% of nodes have 2 or 3. | code read; parse | Turn-angle input is sound. The weakness is classification and suppression rules, not bearings. |
| V11 | Android Auto is currently declared as POI: `CurbWatchCarAppService` with `androidx.car.app.category.POI`, permission `MAP_TEMPLATES`, `minCarApiLevel=1`, library 1.7.0, and one screen `NearbyCurbsMapScreen` (`PlaceListMapTemplate`). The nav engine is Dart; the car side is Kotlin and talks through `AutomotiveState`. | `android/app/src/main/AndroidManifest.xml`, `auto/*.kt`, `build.gradle` | Switching categories or adding NAVIGATION is a Play-review decision, not a code tweak (section 5). |
| V12 | Right/left turn legality is not modelled; `walkable`/`DRIVABLE` keep rw types 1,2,3,4,9 and drop driveways (8), alleys (10), connectors (13). The router forbids U-turns except at dead ends. | `tools/nav/build_road_graph.py`, `router.dart` | Good baseline for the "never illegal" rule in section 2. Private streets and paper streets stay in if LION typed them rw 1 (cannot be checked, V7). |
| V13 | DOT is lowering some NYC limits to 20 mph under Sammy's Law, location by location. | Search result titles only: nyc.gov DOT press releases pr2024 "sammys-law-enactment", pr2024 "reduce-speed-limits-select-locations", pr2025 "nyc-dot-regional-slow-zones" (pages not read) | Posted speed in a bundled file goes stale. Show its age (N14). Treat the "20 mph" detail as INFERRED. |

---

## 1. Instruction quality

### 1.1 What the engine does today (VERIFIED, `maneuvers.dart`, `nav_session.dart`, `street_names.dart`)

- `TurnKind`: depart, straight, slightRight/Left, right/left, sharpRight/Left, uTurn, ramp, arrive. Thresholds: under 25 deg straight, 25-55 slight, 55-135 turn, 135-165 sharp, over 165 U-turn. Car App Library's own bands are 0-10 keep, 10-45 slight, 45-135 normal, 135-175 sharp (V1); ours are coarser, which is fine for speech but the mapping to host types needs a rule (N18).
- A step is emitted only when the street name changes or the angle is a real turn. A same-name slight bend is dropped. Both-ramp straight/slight is dropped (PRIOR R15: no fork cue).
- Ramp entry is "Take the ramp to <first ordinary street after it>". There is no exit number, no off-ramp versus on-ramp distinction, no merge ("Continue onto Cross Bronx Expressway" is the only cue when a ramp meets a highway).
- Prompts: far at `max(350 m, v x 40 s)`, near at `max(70 m, v x 9 s)`, arrival within 30 m; the far prompt is skipped when the approach leg is not longer than `far` (PRIOR R10 flags a leg-indexing slip there).
- Distance words: feet under 528 ft (rounded to 10/50), then tenths of a mile; no "half a mile", no "1 mile".
- Names: `StreetNames.speak` expands abbreviations and ordinals ("East 149th Street"). `isRamp` treats any `EN`, `ET`, `EXIT` token as a ramp.
- Words: all sentences come from ARB keys through `NavStrings` (7 languages); street names are injected as English proper nouns.

### 1.2 Ideas

Format: ID, name, (effort, risk), VERIFIED/INFERRED, overlap, value, spec, plug-in, dependency.

**N01. Speed-banded prompt schedule, "continue for N miles", chaining, speech-duration-aware trigger** (S-M, low). Overlaps PRIOR I2, A5, R10; replaces `NavProfile` constants. INFERRED design on VERIFIED code.
Value: the single biggest felt-quality item. A prompt that ends 3 s before the turn at 25 mph is useless at 50 mph, and one that starts 40 s out is noise on a 100 m block.
Spec:
1. Trigger by time-to-manoeuvre, not fixed distance. For a step at distance `d` and smoothed speed `v` (EWMA over 5 s, floor 3 m/s so stop-and-go does not stretch the schedule), define prompts by role:
   - Heads-up (only if the approach leg is at least 400 m city, 1.2 km highway): `T = 45 s` highway, `T = 30 s` city.
   - Prepare: `T = 18 s` highway, `T = 12 s` city.
   - Action ("Turn left now" or just the instruction): speech must END about 4 s before the turn, so the START trigger is `d_trig = v x (4 + T_speak)`, where `T_speak = utterance_chars / cps`. Start with cps = 13 at TTS rate 0.5 and calibrate in the field (metric M3, section 7). A 55-character prompt then starts about 8 s out.
2. Quote the distance the driver will hear, not the distance at trigger: `d_spoken = d_trig - v x 1.2 s` (the number is heard about 1.2 s in), then round with the existing `NavText.distance` plus two new bands: "half a mile" (0.4-0.6 mi) and "1 mile"; on highways round to 0.25 mi above 0.5 mi.
3. "Continue for N miles": after a manoeuvre, if the next leg exceeds 2 km, say "Continue on the Major Deegan for 3 miles" (post-transition cue). One cue only; suppress if a heads-up falls within 30 s.
4. Chain: if two manoeuvres are under `max(120 m, v x 6 s)` apart, speak the second inside the first ("Turn left on 181st, then immediately right on Amsterdam") and suppress the second's own prompt. The screen already has `thenLine`; the voice only chains for the first step (`NavText.departure`).
5. Fix the far-prompt condition to use the approach leg (`s.alongM - prevStep.alongM`), not `s.legM + approach` (PRIOR R10).
6. Show the guidance-card distance in quantized steps (see N13) while the voice uses the exact schedule.
Plug-in: `NavSession._prompts` (nav_session.dart ~196-205), `NavProfile`, `NavText.announcement`, `NavStrings` (new ARB keys: half mile, one mile, continue-for).
Dependency: `speedMps` smoothing (exists as raw value), field calibration of cps and lead times. No new data.

**N02. Enterable-exit ambiguity engine: keep left/right, fork, merge, "continue straight", and obvious-turn suppression** (M, medium). Overlaps PRIOR R15, A4. INFERRED design on VERIFIED graph structure (`graph.outEdges` is directed, so it already lists only exits you may legally take).
Value: NYC expressway left exits and Y-forks are the cases where an unprompted driver is wrong; today they get silence. It also removes noise where a turn is forced.
Algorithm (the OSRM "intersection" idea; OSRM exposes `entry` flags per bearing and 16 maneuver types, VERIFIED from project-osrm.org docs):
```
at node n reached by edge a, chosen next edge b:
  E = [f in outEdges[n] where f is not the U-turn of a]       // already legal-direction only
  ang(f) = turnAngle(eEndBearing[a], eStartBearing[f])
  if |E| == 1:
      same name -> no step (obvious)
      name changes and |ang| < 25 -> "Continue onto <name>"  (NAME_CHANGE)
      |ang| >= 25 -> "Turn ... onto <name>" (road ends or bends: still needed)
  else:
      siblings = E minus b; nearest = sibling with min |ang(f) - ang(b)|
      gap = |ang(b) - ang(nearest)|
      if gap < 35 deg and both |ang| < 60:   // a fork
          side = ang(b) < ang(nearest) ? left : right
          kind = forkLeft/forkRight  ("Keep left at the fork", add exit/name when known)
      else if |ang(b)| < 25 and any sibling has |ang| >= 60 and the node has >= 3 undirected legs:
          kind = continueStraight ("Continue straight")   // only when the junction is a real choice
      else normal kind via kindFor(ang)
  merge: previous edge is a ramp (rw 9) and b is rw 2 or a lower-class road that continues -> "Merge onto <name>" with side from geometry
```
Rules: do not emit "keep" if the node is an ordinary 4-way grid junction (gap is about 90 deg). Tag each fork with the side of the chosen branch (left exits are common on NYC expressways; the side comes from geometry only, so it is data-supported, unlike lanes, section 1.4).
Plug-in: `Maneuvers.build` loop (maneuvers.dart:62-100), new `TurnKind` values (keepLeft, keepRight, forkLeft, forkRight, merge, offRamp, onRamp, continueOnto), `NavStrings.turn`, `nav_screen._icon` (nav_screen.dart:466), and the Car mapping table (N18, V1).
Dependency: N03 for ramp semantics; unit tests on golden junctions (Cross Bronx at Webster; Bruckner/Deegan interchange; Grand Concourse at Fordham) captured as expected step lists. Risk: wrong "keep" on a skewed grid; mitigated by the 35 deg gap and `>=3 legs` guards, and by a 50-junction field review.

**N03. Ramp semantics and a safe exit-sign parser** (S-M, low). Overlaps and corrects PRIOR A3. VERIFIED data (V8), INFERRED rules.
Value: "Take exit 2 toward Webster Avenue" is how drivers read signs. The naive parse is dangerous (V8).
Spec:
1. Classify each ramp by rw-type transition of the route: highway (rw 2) to ramp = OFF-ramp; non-highway to ramp = ON-ramp; ramp to ramp = continue/keep; ramp to rw 2 = merge. Today only ramp entry from a non-ramp is a step.
2. Parse the name with a grammar, never a single regex:
```
exitToken := 'ET' <num><letters?> (' ' [A-Z])? | 'ET' <num><letter>(-<num><letter>)* | 'EXIT' <num><letter?>
accept as an exit NUMBER only when: token follows the road name and precedes a direction suffix (NB/SB/EB/WB or N/S)
and <num> <= 99 and the following word is NOT a street-type word (ST, STREET, AVE, AV, BL, BLVD, RD, PL, DR)
'ET 125 STREET 2 AVE' -> destination text, not an exit number (street word follows)
'ET 1 D-C-B'          -> exit '1D, 1C, 1B' (speak "exits 1 B through D" or fall back to no number)
```
3. Speak a number only when it comes from the curated exit table (N04 file, key = ramp name key, value = sign text such as `{exit: "2", toward: "Webster Avenue, Bronx Park"}`) OR the grammar yields a plain `<num><letter?>` with a known highway context. Otherwise say "Take the exit toward <street>" (never "the ramp").
4. "Toward" text: the first ordinary street after the ramp already exists in code (maneuvers.dart:86-97). Add a second named destination only from the curated table (NYC signs name boroughs and bridges: "toward Triborough Bridge, Queens").
5. `EN` ramps: describe as "Merge onto <highway> <NB/SB/EB/WB>" using the direction suffix expanded by `_speak` (already has NB/SB/EB/WB).
Plug-in: `street_names.dart` (`isRamp`, new `ExitSign.parse`), `maneuvers.dart` ramp branch, `NavStrings` keys.
Dependency: curated table of about 40 Bronx highway exits (hand-checked against street-level imagery or the NYSDOT/MUTCD sign layout; I could not fetch an open exit-list dataset, so this is UNVERIFIED as a data source and must be built by hand). Honest limit: LION `ET`/`EN` letters are not defined in the DCP metadata I fetched (no mention of EN/ET/EX there), so their meaning above is inferred from the 98 `ET` and 92 `EN` Bronx names.

**N04. Spoken-name layer: aliases, short forms, pronunciation** (S, low). Overlaps PRIOR A2, A7. INFERRED.
Value: "the Bruckner", "the Deegan", "the Concourse", "Sixth Avenue" (LION lists the grid name; many New Yorkers say Avenue of the Americas on signs) and correct "Mosholu", "Boscobel", "Kosciuszko".
Spec: one asset `assets/nav/speech_names.json`, keyed by `StreetNames.key(raw)`:
```
{ "BRUCKNER": {"short":"the Bruckner","say":"the Bruckner Expressway","ipa_hint":null},
  "MOSHOLU": {"respell":"Mo-SHOO-lu"},
  "6 AVE": {"alt":"Avenue of the Americas","speak":"Sixth Avenue","show_both":true} }
```
Voice uses short form after the first mention on a trip; screen keeps the full name. Respellings feed only the TTS string, never the label, and are marked per TTS engine (Google TTS vs Samsung) because engines differ (INFERRED; must be tested on the phone). Toggle "Local names" in Settings (some people want full names, PRIOR A2).
Plug-in: `StreetNames.speak` gets a `forVoice` flag; `NavText` passes it from the TTS path only; asset loaded beside `speed_profile.json`.
Risk: a wrong alias is worse than none: ship 30-60 reviewed entries, each with `reviewedBy` and `date` fields (same review rule as N12).

**N05. Voice queue with priorities, per-segment voices, multilingual name handling** (S-M, low-medium). Overlaps PRIOR I1, R17 and NYE #15; adds the multilingual design. VERIFIED current state: `VoiceReadout.speak` does `await t.stop()` before every utterance (voice_readout.dart, `speak`), so a near prompt truncates a far prompt or "Rerouting"; ducking is set once via `setAudioAttributesForNavigation`.
Spec:
1. Queue with 4 priorities: P0 safety/turn-now (preempts), P1 turn prompt, P2 info (continue-for, limit change, school zone), P3 notices. Rules: never cut a P1 mid-word for P2/P3; a P0 may cut P2/P3 but waits up to 600 ms for a word boundary when possible; drop a queued prompt if its step is already passed (`stepIndex` moved) or older than 6 s (stale prompts are the worst failure).
2. Rate-limit "Rerouting" to once per 30 s (PRIOR I3); do not speak the full first instruction twice.
3. Wait for completion with `awaitSpeakCompletion(true)` (flutter_tts API, INFERRED to exist in ^4.2.5; confirm) before releasing audio focus.
4. Audio focus on Android: request `USAGE_ASSISTANCE_NAVIGATION_GUIDANCE` + `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK` per prompt group and abandon after the last (V6). On the car (N18) the host owns routing; same attributes.
5. Multilingual street names. The sentence frame is translated (ARB), but names are English proper nouns with English ordinals ("East 149th Street"). Read by a Spanish voice they come out wrong. Options in order of safety: (a) split the utterance into frame + name and speak the name with an English voice: `["En 300 pies, gire a la izquierda en" (es-US), "East 149th Street" (en-US)]` as two queued segments sharing one focus session; (b) when the device has no second voice, say the frame and show the name on screen; (c) never invent translated street names (NYC street names are not officially translated, so no "Calle 149 Este"). Needs the segment model in the queue (list of `{text, lang}`), and `NavStrings` to expose frame and name separately (today `announceAhead(distance, instruction)` swallows the street inside the sentence; Korean needs the street first, which `lowerFirst(keep:)` already handles).
6. Language fallbacks exist (`voiceUnavailable`, nav_screen.dart ~523). Keep: never read text in a language the voice does not support.
Plug-in: `core/voice/voice_readout.dart`, `NavSession.speak` callback type (`void Function(String)` becomes `void Function(SpokenPrompt)`), `NavStrings`.
Dependency: field test with the owner's phone TTS engine (Samsung and Google voices behave differently on `setLanguage` availability, INFERRED).

### 1.3 Arrival, destination side, parked-car destinations

**N06. Arrival intelligence: side-of-street, last-block, parked-car destination** (M, medium). Overlaps PRIOR R13, F1, G2; adds the side logic. INFERRED on VERIFIED structures (Snap has seg and offsetM; RoadSeg carries house ranges; V1 has `DESTINATION_LEFT/RIGHT`).
Spec:
1. Side: for the final edge with unit direction `u` and destination offset vector `w` from the edge point to the destination (geocoded or the saved parked-car point), `side = sign(cross(u, w))` (left/right). Fallback when `w` is under 3 m: house parity against the segment's left/right ranges (LION left/right ranges are stored in the graph; odd/even convention is per segment, so use ranges only as a tiebreak, INFERRED).
2. Speak and show: "Your destination will be on the left" at the near prompt, and use `TurnKind.arriveLeft/arriveRight` internally (maps to `TYPE_DESTINATION_LEFT/RIGHT`).
3. Approach-side cost: in the destination-segment branch of the router (router.dart ~172-178) add a terminal penalty `P_side` (start 20 s) when the street is two-way and the destination is on the left (a driver would cross traffic, or a walker would cross), 0 for a one-way or right side. Only for the arrival, never mid-route. It is an additive cost, so A* admissibility is untouched.
4. Parked-car as a destination type: "Take me to my car" uses the stored parked point (the app already stores sessions; never leaves the phone), snaps it, applies steps 1-3, and passes the plate-free segment to the walk planner when the user is on foot (the walking router exists). No external service.
5. Closed destination block (PRIOR R13): allow the destination segment through `blocked`, say "The last block may be closed; park near here" and hand off to Park Here.
Plug-in: `router.dart` (dest branch), `Maneuvers.build` arrive step, `NavText.announcement` for arrive, `nav_controller.dart choose`, `core/session/arrival_plan.dart` (PRIOR F1).
Dependency: none for 1-3; segment-id join for parking (PRIOR F section header).

**N07. Traffic circles** (S for detection, low value, low risk). VERIFIED count: 9 Bronx circle names (V9).
Detect offline: a cycle of one-way rw 1 edges, total length under 400 m, net turning near +/-360 deg (counterclockwise in NYC), at least 3 entry/exit nodes. Instruction: "At the circle, take the 2nd exit onto X" using `ROUNDABOUT_ENTER_AND_EXIT_CCW` with exit number (count enterable exits in circulation order) in the car (V1). NYC circles are irregular (some are plazas, not circles): ship only for circles hand-checked, otherwise N02 fork/keep logic applies. Plug-in: `tools/nav/` detection script and `Maneuvers.build`.

### 1.4 Lane guidance, honestly

- No free lane data (PRIOR B1 reached the same conclusion; V2 shows the host accepts "unknown"). Rule: send no lane objects and draw no lane arrows.
- Data-supported substitutes: the side of the exit or fork from geometry (N02), the number of travel lanes from LION (`number_travel_lanes`, 1.5% unknown) used only to size the pre-warning: on a 3+ lane road widen the heads-up lead by 1.3 (more lane changes), never to name a lane.
- "Use the left two lanes" style wording is allowed only from the curated exit table (N03) where a person has read the sign. UNVERIFIED as a source; start with zero entries.

---

## 2. Route choice

### 2.1 What exists (VERIFIED)

One A* route per request; preferences are cost shaping (toll mode, weather, closures, truck rules, `TurnCosts`) in `RouteConditions`; one extra "cheaper toll" alternative (`nav_controller.dart ~238, 383`); `when` is a single timestamp. Truck routing exists in `conditions.dart` but is not called by the controller (PRIOR R14, NYE F12).

**N08. Alternatives engine with named profiles** (M-L, medium). Overlaps PRIOR L1, L2, M4, NYE #12; adds the algorithm and the avoid-semantics. INFERRED design.
Profiles and exact semantics (each is a cost-model switch plus a unified "unavoidable" report):
| Profile | Cost change | Honest edge case |
|---|---|---|
| Fastest | none | the default |
| No tolls | exists (`TollMode.avoid`) | may add an hour; keeps current threshold logic |
| No highways | multiply rw 2 and ramps (rw 9) by 4 (soft), not block | Bronx is split by the Harlem River and rivers; some trips have no highway-free path. Report "avoids highways except 0.4 mi on Major Deegan". |
| No bridges | multiply rw 3 by 6 (soft) | Bronx is bounded by river crossings, so some trips cannot avoid a bridge; the answer is the least bridge distance and a note, never "no route". Note: PRIOR does not cover this. |
| Fewest turns | scale `TurnCosts` by 3 and add a flat 8 s per manoeuvre | PRIOR L2 |
| Truck / box truck | existing `VehicleProfile` + `RouteConditions.route` fallback ladder | wire it (PRIOR R14). "Commercial" is undefined for vans (NYE #10); label as caution. |
| Scenic | multiply parkway segments (name key `PKWY`, e.g. Bronx River, Henry Hudson, Pelham Bay) by 0.8 | not admissible below 1.0 unless the router is built with `minTimeFactor < 1` (router.dart:50-55, VERIFIED requirement); implement instead as +20% on non-parkway edges so every factor is >= 1. Trucks are barred from parkways (conditions.dart:103 VERIFIED). |
Alternatives by the penalty method (INFERRED, standard): route 1 = best. Penalise route-1 edges (x1.4 time) and re-route; accept the candidate if: length shared with route 1 under 70%, true-cost time under 1.3 x best, and local optimality (the detour is not just a wiggle: take two points on the candidate 1/3 and 2/3 along; the sub-path between them must be within 10% of the true shortest path; this is the standard "T-test"). Maximum 3 shown, each with one differentiating sentence (NYE #12 "why this route").
Performance: each `route()` allocates three typed arrays of 161,728 entries (PRIOR section 0). Run the 3-4 searches in a background isolate (PRIOR H3) with a tight heuristic (PRIOR R5), or the preview will stall.
Plug-in: `nav_controller.dart choose/preview`, `conditions.dart` (profile enum), `router.dart` (no change required).

**N09. Arrive-by and leave-by with time-dependent costs** (S-M, low). Overlaps PRIOR G2, E3, NYE #17; adds the fixed point and the buffer rule. INFERRED.
Algorithm:
```
leave_by(T_arrive, dest, buffers):
  t = T_arrive - ETA(depart = T_arrive)               // first guess
  repeat 3 times: t = T_arrive - ETA(depart = t)      // ETA uses time-dependent edge cost (pass depart + g[e] into timeFactor; FIFO holds because factors are >= 1)
  buffer = max(300 s, 0.5 x (P80_ratio - 1) x ETA)    // P80_ratio from TrafficModel hourly spread (max/mean of that cell)
  plus park_search (PRIOR F1) + walk (walking graph) + ASP move-by if relevant (PRIOR G2)
  return t - buffer, and the three numbers shown separately
```
Show "Leave by 8:05 (arrive 8:50 at the earliest, 15 min buffer, about 6 min to find a spot: estimate)". Alarm via the existing reminder code (PRIOR M2). Honest: with 3 weeks of sensor data (about 3 samples per cell, PRIOR section 0) the P80 ratio is a placeholder; label ranges as estimates until field data exists.
Plug-in: `router.dart` (`_edgeTime(e, when)` takes `when + g`), `conditions.dart TrafficModel.factor` (also fix the time-zone read, PRIOR R23), `nav_controller.dart`.

### 2.2 Known shortcuts: a safe, legal-only, community-curated mechanism

**N12. Local Knowledge Layer ("local tips")** (M-L, medium-high unless the safeguards below are built first). INFERRED design; nothing like it exists in the repo. This is opt-in, reviewable, and can only nudge routes along streets the legal graph already allows.

#### Principle
The router's graph is the single source of legality. A tip is a hint about preference, never a permission. A tip can raise or lower nothing that makes an illegal movement possible. If a tip conflicts with anything the router knows (closure, truck rule, U-turn rule, learned "can't turn here"), the router wins and the tip is dropped for that trip.

#### What a NYC local actually knows, and what we can and cannot back with open data
| Kind of local knowledge | Verifiable from open data? | Mechanism |
|---|---|---|
| Toll differences between crossings (free Harlem River bridges vs RFK, Henry Hudson $3.42 vs the free Broadway/University Heights bridges) | YES for price (`assets/nav/tolls.json`, verified 2026-12-02, includes RFK 7.46 E-ZPass, Whitestone, Throgs, Henry Hudson 3.42). Typical load per crossing from MTA hourly counts is listed in NYE #11 (not re-verified here). Live delay: NO. | Existing toll pricing plus the crossing chooser (NYE #11). Express as a tip of kind `crossingChoice` so the explanation is shown. |
| "Take the Bruckner, not the Cross Bronx, off-peak" or "Deegan to the Triborough, not Third Ave" | PARTLY: time-of-day congestion by borough exists (3 weeks, 24 Bronx sensor links, PRIOR E1). Per-road reliability: NO. | Soft penalty on the usual choice at specific hours (below). Label "local tip, not measured by data". |
| Rush-hour cut-throughs on side streets | NO. Sensor feed is arterials/highways only (PRIOR section 0). Cut-through feasibility (one-way direction, width) IS in the graph. | Allowed only as an opt-in tip that must pass the legality gates and a measured-saving gate (below) before it is called a shortcut. |
| School-hours congestion around a school block (about 07:45-08:30 and 14:30-15:30 on school days) | NO measurement. School locations: a free DOE/City layer exists but I did not verify its dataset id (UNVERIFIED). School calendar: not verified. | Mild avoid (x1.15) on school-fronting segments on school days; strictly a penalty on the usual way, never a route through anything. Needs an id and a calendar. |
| Alternate-side "move-the-car" windows narrowing streets (double parking) | NO as a measured effect. The app already holds ASP rules per segment and the holiday calendar through 2027 (NYE #4). | A tip kind `aspNarrowing` (x1.1 to 1.2 on streets with 2 or fewer lanes during the ASP window, 90 minutes). Treat as an experiment; A/B it in the field before shipping on by default. |
| Which lane/left-turn bays, light timing, blocked boxes, police presence | NO (no signal feed, no lane data, no incident feed; PRIOR section 0, tier ladder) | Do not claim. Out of scope. |

#### Tip schema (a pack file `assets/nav/local_tips.json`, versioned, signed by release)
```json
{ "id": "tip-0007", "kind": "avoidWindow | preferCrossing | aspNarrowing | schoolBias | note",
  "geometry": {"edges": [{"physicalId": 46810, "dir": "FT"}], "polyline": "<encoded, for matching/QA>", "tolM": 12},
  "when": {"dow": [1,2,3,4,5], "from": "07:00", "to": "10:00", "holidays": "skip", "tz": "America/New_York"},
  "vehicle": ["car"],
  "effect": {"op": "penalty", "factor": 1.35},
  "why": "Usually backs up at the Triborough approach 07:00-10:00 (local report; sensors cover only part of it).",
  "evidence": [{"type": "localReport", "n": 3}, {"type": "sensorLink", "id": "i4gi-tjb9:<link>"}],
  "review": {"status": "approved", "by": ["rev-1","rev-2"], "date": "2026-11-20", "expires": "2027-11-20"},
  "legality": {"checkedAgainst": "inkn-q76z modified 2026-11", "ok": true} }
```
Design choices:
- `effect.op` is a penalty (factor >= 1.0) on the *usual* road, never a discount below free-flow. That keeps the router admissible without changing `minTimeFactor` (router.dart:50-55, VERIFIED requirement), and makes a bad tip fail soft: a driver is steered off a road that is usually fine, not onto one that is illegal.
- `geometry` uses LION `physicalid` (the centerline layer carries it, and our fetch already requests it, VERIFIED in fetch_centerline.py) plus a polyline for QA; the graph has no segment id today (PRIOR F section header), so the same CWG trailing-section join that parking needs is a dependency.

#### Hard safety gates (enforced in code at load AND at route time; the curator is never trusted)
1. Legal-graph only: every tip edge must exist as a drivable directed edge in the CWG, in the stated direction, with rw type 1, 2, 3, 4 or 9. Else the tip is rejected at load.
2. No new movement: a tip cannot add an edge, a turn, or reverse a one-way; it only changes the cost of edges the router can already reach. A tip with an ordered edge sequence is applied as a sequence penalty on the competing path, not as a forced path.
3. No dead-end or no-through tips: reject any tip whose edges include an `seglocstatus = I` segment (dead-end, V7) unless it is the destination block; reject a tip whose chain re-enters the same node.
4. No private, paper or restricted streets: the free API cannot identify private streets (V7), so the gate is human: the review checklist requires a street-level image check, and tips cannot touch an rw type outside 1/2/3/4/9. Alleys, driveways, connectors and step streets are not in the graph at all (V12).
5. No turn restrictions guessed: tips never include a turn at a node unless both edges are in the graph AND the node is not in the learned "can't turn here" list (PRIOR B3). Left turns from a divided avenue are rejected by default (PRIOR B4: median crossings are not modelled; field list first).
6. Vehicle gates: truck profiles skip tips marked `car`; truck rules (`_truckBlocked`) and clearance run after tips.
7. Time gates: tips have `expires`; expired tips are inert and listed for re-review. A tip never applies outside its `when` window or on a holiday if `holidays: skip`.
8. Measured-saving gate for the word "shortcut": a CI job replays every tip on the shipped graph for 10 sampled origin-destination pairs and reports the time delta with and without it. If the tip does not change the route in at least 3 of 10 pairs or never saves time in the router's own model, it is labelled "preference", not "shortcut". Saved time is never added to the ETA unless a sensor-backed or field-measured saving is recorded (otherwise the ETA would lie).
9. Kill switches: global opt-in toggle (off by default, in Settings > Navigation), per-tip "never use this tip", and a visible line on the route card: "Local tip used: <why>. Tap to see, tap to turn off."
10. Privacy: tips are static files in the app pack. No upload of routes. A "this tip was wrong" action produces a prefilled text with the tip id only (no location trace), shared through the OS share sheet.

#### Review process (no backend, no spend)
Contributors file a GitHub issue from a template (kind, street names, direction, times, why, personal-experience yes/no). Two reviewers (one must be a different person from the author) check legality on a map and imagery, run the CI replay, and merge a JSON edit by pull request. The app ships the file with each release and with pack updates (GitHub Releases is the free host proposed in NYE section 7). Tips auto-expire after 12 months. The git history is the audit trail.

#### What can not be verified (state it in the UI and the docs)
Whether a cut-through is actually faster at 8:15 on a Tuesday; whether a block is blocked by double parking, a school pick-up line or a garage queue; whether a turn is physically permitted at a given intersection (the open data covers about 2% of Bronx segments, tier ladder). These claims rest on reviewer experience. The app must therefore never present a tip as a fact about travel time, never rank a tip above a legal alternative the router prefers by more than the penalty, and never lower an ETA because of one.
Plug-in: new `core/nav/local_tips.dart` (loader, gates, `EdgeTimeFactor` wrapper chained in `conditions.dart timeFactor`), `nav_screen` preview card line, Settings registry entry, CI test under `test/`.
Dependency: segment-id join (CWG trailing section), N16 (dead-end flag), review volunteers. Ship phase 1 with `preferCrossing` and `avoidWindow` only; hold `schoolBias` and `aspNarrowing` until an id and a field result exist.

---

## 3. Rerouting stability, off-route, GPS loss, speed limits

### 3.1 Current behaviour (VERIFIED, `nav_session.dart`)
Off-route when `cross > max(35 m, 1.5 x accuracy)` on 2 consecutive fixes, or once beyond 80 m; accuracy above 60 m is ignored; reroute throttled to 8 s; reroute snaps to nearest road within 120 m, direction-blind, highway penalty (PRIOR R8); projection ignores heading and can jump forward (PRIOR R6); progress never moves back by more than 40 m.

**N10. Reroute governor (state machine with stability rules)** (M, medium). Overlaps PRIOR D1, D2, C1, R6-R9; adds an explicit specification. INFERRED.
States: `onRoute` -> `suspect` -> `confirmedOff` -> `rerouting` -> `holdAfterReroute`. Transition rules:
1. No off-route decisions when `speed < 2 m/s` (a stopped car near a lane edge or a GPS wander at a red light is not a deviation) or `accuracy > 60 m`.
2. `suspect` when `cross > thr`, with `thr = max(35 m, 2.0 x accuracy, speed x 1.5 s)`. `confirmedOff` when ANY of: `cross > hardThr (80 m or 3 x accuracy)`; or 3 consecutive fixes (or 6 s) beyond `thr` AND `cross` is non-decreasing over those fixes; or the route's next manoeuvre point was passed by more than 30 m along the driver's heading while the lateral error is under `thr` and the next edge leaves the route (missed turn: reroute at once, bias to rejoin).
3. Parallel road: a speed/posted mismatch (GPS speed 15+ m/s on a segment posted 25 mph, `speedGuessed` false) adds weight to `suspect` (PRIOR C2).
4. Reroute origin: the matched edge consistent with the driver's heading (PRIOR C1), not the nearest road.
5. Stickiness: the new search adds a small non-negative extra cost per edge not in the old route (4 s per edge, capped at 60 s total) via the existing `EdgeExtraCost` hook, so the new route tends to rejoin the old one instead of inventing a new corridor. It is additive, so A* stays admissible.
6. Anti-flap: after a reroute, `holdAfterReroute` for 20 s (no new off-route reroute unless `cross > hardThr`); at most 3 reroutes in 2 minutes, then freeze to "rejoin only" and show "Having trouble matching the road" (no further voice).
7. Proactive improvements are OFFERS, never silent switches: re-check every 3 minutes; offer only if saving exceeds `max(180 s, 10%)` AND the new route shares its first 500 m with the old one OR the driver confirms; show as a Car App `Alert` (10 s recommended, V3) or a phone card; speak only if the saving exceeds 5 minutes.
8. Voice: say "Rerouting" at most once per 30 s (N05); tell the new first step, not the full route.
9. Car: show `Trip.Builder.setLoading(true)` during recomputation; do NOT call `navigationEnded` (V3).
Metrics: reroutes per 10 km, flap events, false-reroute rate (M4, section 7).
Plug-in: `NavSession.onPosition/_reroute/_project`, `router.dart` (extraCost), `road_graph.snap` (accept heading candidates).
Dependency: PRIOR C1 matching (shares code).

**N11. Route-constrained dead reckoning with uncertainty** (M, medium). Overlaps PRIOR C3, R22. INFERRED on VERIFIED dead code (`dead_reckoning.dart` extrapolates a straight line from the last fix with `maxGap = 60 s`; zero call sites).
Spec:
1. Detect loss: no fix for 2 s while last speed > 3 m/s, or accuracy jumps above 100 m, or the fix leaps farther than `speed x dt + 60 m` (multipath teleport in canyons).
2. Advance `alongM` along the planned geometry (not on the last heading) at the held smoothed speed; decay speed 3% per second after 10 s of silence (traffic is likely); freeze when speed under 1 m/s at last fix.
3. Horizon: inside segments tagged tunnel (rw 4), allow `min(remaining tunnel length + 150 m, 120 s)`; elsewhere 30 s, then show "Searching for GPS" and stop speaking new manoeuvres. Tunnels in the data: Hugh L Carey (Manhattan 57, Brooklyn 6), Queens Midtown (22+20), Lincoln (12), none in the Bronx (PRIOR section 0, VERIFIED); covered highway stretches (Cross Bronx under buildings) are NOT tagged rw 4, so detect empirically by fix gaps and keep the gap locations on the device only.
4. Uncertainty `sigma = 8 m + 0.08 x metres travelled since the last fix`. Suppress a spoken "turn now" when the manoeuvre lies within `sigma` of the estimate; allow the earlier far/prepare prompts, and a "Continue straight in the tunnel" reassurance.
5. UI: mark the puck as estimated (dashed ring, no pulsing), show "Estimated position".
6. Optional sensor: use the accelerometer variance to detect a full stop (freeze) in stop-and-go tunnels (INFERRED, adds a sensors plugin and battery cost; not needed for v1).
7. Never reroute from an estimated position (N10 rule: `accuracy` is treated as bad).
Plug-in: `NavController` watchdog timer (owns the stream, nav_controller.dart ~492), `NavSession.onPosition` (accept synthetic fixes with `estimated: true`), `dead_reckoning.dart` rewrite.

**N16. Use the free LION fields we already could fetch; data-quality pass** (S, low). New, VERIFIED (V7).
Add `seglocstatus`, `status`, `modified_date`, `rwjurisdiction` to `tools/nav/fetch_centerline.py FIELDS`, and store in a CWG trailing section (versioned; the CWG already carries per-segment flags, so a bit for dead-end `I` costs 1 bit).
Uses: (1) a dead-end flag lets N02/N06 avoid "keep straight" confusion at cul-de-sacs, lets N12 reject dead-end tips, and lets the circling assistant stop suggesting dead ends (PRIOR D3/F4); (2) `modified_date` gives a per-segment staleness stamp for the speed-limit display (N14) and the pack "data as of" line; (3) `status` 4 and 5 (38 rows) need a look: meaning not found in the metadata I fetched, so UNVERIFIED; check before using; (4) `rwjurisdiction` 3 (4,238) and 5 (37): meaning not found; could separate state/city roads for the truck or speed-limit logic, UNVERIFIED; (5) record that FeatureTyp (private/paper streets) is only in DCP's full LION download, not in this API: if the owner wants private-street exclusion, the LION file from DCP (BYTES of the Big Apple) must be pulled and joined on `physicalid`, a free but larger ETL (INFERRED effort M).
Plug-in: `tools/nav/fetch_centerline.py`, `build_road_graph.py` (flags), `road_graph.dart` (`RoadSeg` getters).

### 3.2 Speed limit display and warnings

Current (VERIFIED): the sign shows the posted limit unless `speedGuessed` (7.6% of segments); sign colours use warm off-white `#F1EDE3` (nav_screen.dart:461); no warning behaviour exists.

**N14. Speed limit: freshness, soft over-limit cue, camera-free school-zone note** (S, low-medium). Overlaps PRIOR M5, tier ladder (school camera note). INFERRED.
1. Freshness: show the limit only if the segment is not guessed AND the pack is under 12 months old; show pack date in Settings and in the diagnostics view. Sammy's Law is changing limits location by location (V13), so a bundled number can be wrong with no warning; add the line "Posted limits come from a city file dated <date>; signs rule."
2. Over-limit cue, three levels, never audio by default: limit shows warm amber ring at `v > limit + 3 mph` for 5 s (debounce; GPS speed noise about +/-0.5 m/s), red ring at `limit + 10 mph`. Optional single soft chime (setting, off by default), at most once per 60 s. The cue is a courtesy, never a claim that a ticket will or will not happen.
3. Cameras: NYC does not publish camera locations (NYE section 2, tier ladder). Do not draw or infer them. Offer a general note once per trip near schools only if a school layer is shipped (needs the unverified dataset id); otherwise a single onboarding line: "School-zone cameras run in about 750 zones, all day, and ticket above the limit by more than 10 mph" (that text is from DOT via the tier ladder and NYE; not re-fetched here).
4. When the limit is unknown, show nothing (current rule is right). Do not show "25 default": hidden is honest.
5. GPS speed quality: use `speedAccuracyMetersPerSecond` when the platform gives it (Android API 26+, INFERRED) and skip the cue when accuracy is poor.
Plug-in: `nav_session.speedLimitMph` (also fix the rescan, PRIOR R24), `nav_screen._limitSign`, Settings registry, N16 for `modified_date`.

---

## 4. Screen design: glare, eye comfort, glance time

### 4.1 Rules (some VERIFIED requirements, some INFERRED design standards)

**N13. Navigation palette with a luminance ceiling, quantized updates, no animation, tests** (S, low). Overlaps PRIOR J1, R19; adds numbers and tests.
VERIFIED current violations: pure white `#FFFFFF` ring at `nav_screen.dart:198`; light high-contrast surface `0xFFFFFFFF` at `app_theme.dart:90` and a blend toward pure white at `:74`; fixed route-line colour `#4C9AFF` (PRIOR R19). The speed sign uses `#F1EDE3` and `#14181F` (good).
Spec:
1. A dedicated `NavPalette` used only by the nav screen and the car side, with no `0xFFFFFFFF` or `0xFF000000` anywhere. Dark theme: text `#E6E9EE` (existing onSurface), surfaces `#10151C` to `#1B222C`, route line `#5AA2FF` with a 1.5x casing in `#0B1220`. Sun theme: surfaces warm off-white `#F1EDE3`, text `#14181F`, route line `#1F5FBF` with a `#F1EDE3` casing. All text at or above 7:1 contrast against its surface, route line at or above 3:1 against both the map land colour and the casing (WCAG 1.4.11 already cited in `app_theme.dart:60`).
2. A golden test: scan the nav palettes for any colour at or beyond L* 96 or at or under L* 4, plus a contrast table asserting the ratios above. High-contrast accessibility mode keeps its pure colours because the user chose it, but nav ignores it for the map overlay unless the user's setting demands it (low-vision users win).
3. No pulsing or blinking anywhere on the guidance screen; the Android Auto criteria forbid animated elements (SA-1, V5) and flashing draws the eye. The next-turn arrow swaps instantly; progress bars step; the "estimated position" ring is static.
4. Quantize on-screen distance so digits do not churn: under 50 m in 10 m steps; 50-200 m in 25 m; 200-500 m in 50 m; then 0.1 mi; update at most once per second. Use tabular-figure fonts so digits do not shift width.
5. Day/night without a network: compute sunrise/sunset from lat, lng and date with the standard NOAA solar equations (offline, no key) plus 20 minutes of civil twilight, and flip palettes with a 60 s cross-fade only at the moment of change (a one-time 300 ms fade is acceptable on the phone; none on the car, where the host sets it: MR-1, V5). Provide "always dark", "always sun", "auto".
6. Brightness policy: never override system brightness; the app can suggest "Reduce screen brightness at night" via a one-line tip (writing system brightness needs a permission we should not add).
7. Tunnel-exit glare is the host's problem on the car; on the phone do not flash a bright map: keep the dark basemap style during guidance when auto says night.

**N15. Glance budget and layout** (S, low). Overlaps PRIOR J2, J3, R21. INFERRED.
- Industry targets (NHTSA visual-manual guidelines: single glance up to about 2 s, total about 12 s per task) are from general knowledge and not fetched here: INFERRED. Design to them anyway.
- Guidance card: manoeuvre icon (64 dp) + distance in 36-40 sp bold + one instruction line at 22 sp (today 30 sp / 19 sp, nav_screen.dart:500-501, VERIFIED) + street name on its own line when it fits; cap at 2 text lines at 1.3x system scale, elide the street name, never the distance.
- "Then ..." line only when the next-next manoeuvre is within 150 m or 10 s (today always shown at 15 sp).
- Speed limit, ETA and remaining distance are second tier (16 sp, 70% emphasis) and never move.
- Bottom controls: End requires press-and-hold or an undo snackbar (PRIOR R21); Mute is a 56 dp target.
- One tap on the card repeats the last prompt (PRIOR I4).
- Never show a text field or list during motion; search and preview only when `speed < 3 m/s` or when the car host allows (parked).
Plug-in: `nav_screen.dart` guidance card (~485-560).

### 4.2 Android Auto: what the library permits and what the app would need

VERIFIED requirements: V1 to V6 (above). Gaps between those and the repo (V11):
1. Category: today POI, `MAP_TEMPLATES`. NAVIGATION needs the category, `NAVIGATION_TEMPLATES`, and `NavigationTemplate` (NAVIGATION-only API). Whether one `CarAppService` may declare both POI and NAVIGATION is UNVERIFIED (PRIOR K1 says the same). Options: (a) a separate build flavor for the navigation listing; (b) a second service in the same app (UNVERIFIED if Play accepts one app with two categories); (c) drop POI/parking in favour of NAVIGATION and show curbs as map content. Decide with the owner before any Kotlin; ask in the Play Console pre-review path.
2. Map surface: `NavigationTemplate` expects the app to draw the map on the car surface via `AppManager.setSurfaceCallback`. The phone map is MapLibre inside Flutter (`maplibre_gl`, pubspec line 17, VERIFIED); a Flutter view cannot be handed to the car host's `Surface` as is. This is the largest technical risk (INFERRED): plan a native MapLibre Android renderer on the Kotlin side, fed by the Dart engine over the existing `AutomotiveState` channel, and a headless Dart isolate for the nav engine when the phone UI is not foreground. Prototype before committing (S-M spike, effort).
3. Engine to host: map `NavStep` to `Maneuver` (table below), build `Step` with cue text, `Trip` with `Destination` and `TravelEstimate` (ETA, remaining time, remaining distance), call `navigationStarted` on Start, `updateTrip` on each fix (quantized), `setLoading(true)` while rerouting, `navigationEnded` only on user end or arrival (V3). Handle `onStopNavigation` by silencing voice, notification and cluster output (V3, NF-5).
4. Notifications: ongoing, `CATEGORY_NAVIGATION`, `CarAppExtender` (NF-3). Cluster: send next-turn info (NF-4) and render map tiles only (NF-9).
5. Audio: focus with navigation-guidance usage and may-duck (V6, DD-1).
6. Test drive mode (NF-7): implement `onAutoDriveEnabled` to simulate the chosen route (N19).
7. Intents (NF-6): handle navigation intents (geo: and navigation URIs) in `onCreateScreen` and `onNewIntent`.
8. Voice (VC-1): Gemini/Assistant commands: needs a defined intent set; scope it (INFERRED).
9. Template budget: search (ListTemplate or search template) -> route preview -> `NavigationTemplate`; 3 of 5 templates, and refreshes of the same type are free (V4).
10. Alerts: `Alert` only inside `NavigationTemplate`, 10 s recommended; use for "faster route found" and "reroute ahead" (V3).
11. Speed limit and obstructions: may be drawn in the safe area of the map (NF-2); manoeuvre text, lane guidance and ETA must use template components.
12. Min car API level: manifest says 1 (V11). Some of the above need a higher level; read the template reference at build time instead of guessing (PRIOR section 0 also warned about this).

Maneuver mapping table (our kind -> `Maneuver.TYPE_*`, V1):
| Our kind (after N02/N03) | Host type |
|---|---|
| depart | DEPART |
| straight / continueOnto with new name | STRAIGHT / NAME_CHANGE |
| slightLeft/Right | TURN_SLIGHT_LEFT/RIGHT |
| left/right | TURN_NORMAL_LEFT/RIGHT |
| sharpLeft/Right | TURN_SHARP_LEFT/RIGHT |
| uTurn | U_TURN_LEFT (NYC: left U-turns only where signed; the router allows only dead-end U-turns) |
| keepLeft/keepRight | KEEP_LEFT/RIGHT |
| forkLeft/forkRight | FORK_LEFT/RIGHT |
| merge | MERGE_LEFT/RIGHT/SIDE_UNSPECIFIED |
| onRamp | ON_RAMP_*_LEFT/RIGHT by angle band |
| offRamp | OFF_RAMP_SLIGHT/NORMAL_LEFT/RIGHT |
| circle | ROUNDABOUT_ENTER_AND_EXIT_CCW with exit number |
| arrive | DESTINATION_LEFT/RIGHT (N06) |
Our angle bands are coarser than the host's (V1: 0-10 keep, 10-45 slight, 45-135 normal, 135-175 sharp); map from the numeric angle, not from our label.

**N19. Test-drive (simulated navigation) mode** (S-M, low). VERIFIED requirement NF-7 and `onAutoDriveEnabled` (V5, V6). The repo already has simulated drives in tests (tier ladder, "Simulated drives only"); promote it to a product feature: "Test drive" from a chosen route that feeds synthetic fixes into `NavSession.onPosition` at 1-1.5x real speed, with a visible banner, never talks to the car unless asked, and is the entry point `onAutoDriveEnabled` triggers. It also doubles as the field-test replay harness (N20) and the demo path for Play reviewers. Plug-in: new `features/nav/sim_driver.dart`, `NavController.start(fixSource)`.

**N18. Android Auto navigation path (engine-to-host adapter and map surface)** (L, high, blocked by decisions). Overlaps PRIOR K1, tier ladder tier 3. Scope as the 12 points above. Recommended order: N19 test drive and N02/N03/N06 (maneuver richness) first; then a map-surface spike; then the Kotlin adapter; then DHU testing; then a Play review. CarPlay stays blocked (Apple entitlement, PRIOR K3).

### 4.3 Play review for a navigation category

VERIFIED: the app must belong to a supported category (Navigation, POI, IoT, Weather) to be listed for Android Auto and AAOS, and must meet the templated-app requirements and the car-app quality criteria (developer.android.com/training/cars/apps). The review process itself is not described on the pages I fetched (UNVERIFIED how long it takes or how strict). Pre-submission checklist from V5 and V6: NF-1 to NF-7, NF-9, DD-1, VC-1, MR-1, SA-1, VD-1, `onAutoDriveEnabled` verified with `adb ... AUTO_DRIVE`, drive restrictions respected (parked-only for text entry, INFERRED), and a privacy policy that states on-device-only location (already the project's stance).

---

## 5. Accessibility

**N17. TalkBack, haptic turn cues, large type** (S, low). Overlaps PRIOR J4, R18. INFERRED on VERIFIED code: one `Semantics(liveRegion: true)` wraps the whole guidance card including the distance (nav_screen.dart:494), so TalkBack re-announces at every metre; haptics exist only as `AppHaptics.confirm()/tap()` in map flows (VERIFIED by grep), not in navigation.
Spec:
1. TalkBack: the live region contains only the instruction text; changes of distance are announced at fixed thresholds (500 m, 200 m, 50 m) through a separate polite announcement; TalkBack users keep voice guidance (do not suppress TTS, but duck it below TalkBack speech: use one speech path when TalkBack is on and say so in Settings). `Semantics.sortKey`: instruction first, then distance, then ETA, then controls. Labels via `NavStrings` so they are translated.
2. Haptic turn cues (optional, off by default, for noisy cars, hearing loss, and phone-in-pocket): distinct patterns the driver learns without looking: left = two short pulses, right = one long pulse, arrive = three short, off-route = one long + two short (INFERRED patterns; Android `VibrationEffect` waveforms via a small platform channel or the `vibration` package is not in the pubspec, so this adds a dependency or a native method; check). Fire at the prepare time (N01), not at the exact turn. Ship with a "feel the patterns" practice screen used while parked. Never vibrate in the car host mode.
3. Large type: respect `MediaQuery.textScaler` up to 2.0 on the guidance card with the layout rules in N15 (distance never elided); at scale above 1.6 hide the "Then" line and the speed-limit sign shrinks to a fixed 56 dp rather than scaling. Test at 130% and 200% font scale and at display size large.
4. Colour is never the only signal: the over-limit cue (N14) also changes the label; verdict icons already carry words (`app_theme.dart` comment, VERIFIED).
5. Voice rate and volume independent of the media volume where the platform allows (INFERRED).
6. Switch Access and keyboard focus order on Fold 5 two-pane (NYE #29): defer.
Plug-in: `nav_screen.dart` (Semantics tree), a new `NavHaptics` helper called from `NavSession` prompt events, Settings registry (`settings_registry.dart ~464` already has the haptics setting).

---

## 6. Field tests: what to measure

All logging is on the device and exported by the user; no upload. Run with a passenger operating the phone and annotating; the driver never reads the phone. Before the first drive replay the route in N19's simulator to catch crashes. Start from hypotheses, not targets; revise after the first 10 drives (PRIOR section 4 lists the first five tests: cold route time, Cross Bronx/Deegan matching, ETA vs actual, closed destination blocks, GPS-denied runs; they stand).

| # | Metric | How measured (on device) | Initial hypothesis / pass line | Informs |
|---|---|---|---|---|
| M1 | Prompt lead time: seconds between end of speech and the manoeuvre point | log `t_speech_end`, `t_pass` per step | city 6-12 s, highway 12-25 s; under 3 s counts as late | N01, N05 |
| M2 | Late/missed prompts per 100 manoeuvres; truncated prompts per drive | step passed with no near prompt; TTS `onCancel` before `onComplete` | 0 truncated; under 2 late | N01, N05 |
| M3 | TTS characters per second and start latency | TTS start/complete callbacks, text length | calibrates `cps` (13 assumed) and latency | N01 |
| M4 | Reroutes per 10 km; false reroutes (back on the old route within 30 s); flap events (2+ reroutes in 60 s) | `NavSession.rerouteCount` plus timestamps | under 1 per 10 km on a no-deviation drive; 0 flaps | N10 |
| M5 | Time to first reroute prompt after a deliberate wrong turn | stopwatch against log | under 8 s city | N10 |
| M6 | Wrong-road seconds on Cross Bronx/Deegan/BQE with service roads (ground truth: observer notes the lane) | matched edge vs annotated truth | 0 s on main line | PRIOR C1/C2, N10 |
| M7 | ETA error: signed and absolute percent at 25/50/75% of the trip, by hour | predicted remaining vs actual | median absolute error under 15% (current model likely biased fast, PRIOR R12) | N09, PRIOR E1-E4 |
| M8 | GPS loss: dead-reckoning error at tunnel exit (m), time to re-lock (s), false prompts during the gap | surveyed exit point vs estimate; gap log | exit error under 50 m on a 1 km gap; 0 false "turn now" | N11 |
| M9 | Speed-limit sign accuracy: sample 50 segments by photo of signs, count mismatches; time over limit shown | manual survey plus log | at most 2 of 50 wrong; any wrong value is a bug in the pack date logic | N14, N16 |
| M10 | Over-limit cue false positives per hour | log cue events vs a second GPS speed source (e.g. car OBD display, passenger reads speedometer) | under 1 per hour at steady speed | N14 |
| M11 | Glance coding: dash camera on the passenger side, code eyes-off-road per glance and per manoeuvre (a second person codes the clip) | video | single glance under 2 s; total under 12 s per manoeuvre (INFERRED targets) | N13, N15 |
| M12 | Legibility: noon sun and night, 1-5 rating by 5 people, plus a photographed luminance/contrast read | questionnaire plus a gray card photo | at least 4 of 5 for the manoeuvre arrow in direct sun | N13 |
| M13 | Haptic cue recognition: parked, identify left/right/arrive/off-route patterns blind | tally | at least 95% correct after practice | N17 |
| M14 | TalkBack pass: complete a route with TalkBack on; count over-announcements per minute | log of announce events | under 2 per minute while moving | N17 |
| M15 | Frame drops and battery/thermal: `FrameTiming` jank count, battery %/hour, `BatteryManager` temperature, fix rate | PRIOR section 4 item 1 and H4 | under 1% jank; under 12%/hour on screen | PRIOR R4, H4 |
| M16 | Car host (when built): time from `updateTrip` to render, template-quota errors, cluster text present | DHU logs | 0 quota errors | N18 |
| M17 | Local tips: paired A/B on the same origin-destination at the same hour on alternate days, at least 20 trials per tip before any tip is called "verified"; wrong-tip reports; legality audit of each driven path | trip log (tip id only) plus the audit sheet | a tip stays "preference" until its median saving exceeds its variance | N12 |
| M18 | Circles/forks/exits: per-junction review of the spoken text on 50 junctions chosen from the golden list | observer scoring | no wrong "keep"; no "exit 125"-type errors | N02, N03, N07 |

---

## 7. Top 20, ranked

Ranking = (value to a New Yorker driver x certainty) / (effort x risk), with trust-critical correctness ahead of polish. Each row: idea, effort, risk, dependency, where it plugs in, status of the evidence, overlap.

| Rank | ID | Idea | Effort | Risk | Dependency | Plugs into | Evidence | Overlap |
|---|---|---|---|---|---|---|---|---|
| 1 | N01 | Speed-banded prompt schedule, speech-duration-aware trigger, "continue for N miles", chaining | S-M | low | field calibration of cps/lead times | `nav_session._prompts`, `NavProfile`, `NavText`, ARB keys | INFERRED design on VERIFIED code | PRIOR I2, A5, R10 |
| 2 | N05 | Voice queue, priorities, ducking/focus, English-name segment in non-English frames | S-M | low-med | TTS test on owner's phone | `voice_readout.dart`, `NavSession.speak`, `NavStrings` | VERIFIED current stop-before-speak; INFERRED rest | PRIOR I1, R17, I3 |
| 3 | N02 | Enterable-exit ambiguity engine: keep, fork, merge, continue-straight, obvious-turn suppression | M | med | N03; golden junction tests | `Maneuvers.build`, `TurnKind`, `nav_screen._icon` | INFERRED on VERIFIED graph; OSRM method VERIFIED | PRIOR R15, A4 |
| 4 | N03 | Ramp semantics (on/off/merge) and safe exit-sign grammar plus curated table | S-M | low | hand-built exit table | `street_names.dart`, `maneuvers.dart` ramp branch | VERIFIED names (V8); table UNVERIFIED as a data source | corrects PRIOR A3 |
| 5 | N10 | Reroute governor with stickiness, hold-off, offers instead of switches | M | med | heading-aware matching (PRIOR C1) | `NavSession.onPosition/_reroute`, `EdgeExtraCost` | INFERRED on VERIFIED code | PRIOR D1, D2, C1, R6-R9 |
| 6 | N04 | Spoken-name table: aliases, short forms, respellings, 30-60 reviewed entries | S | low | review step; TTS test | `StreetNames.speak(forVoice)`, asset | INFERRED | PRIOR A2, A7 |
| 7 | N13 | Nav palette with luminance ceiling, quantized digits, no animation, golden tests | S | low | none | `nav_screen.dart`, `app_theme.dart`, new `NavPalette` | VERIFIED violations; SA-1 VERIFIED | PRIOR J1, R19 |
| 8 | N06 | Arrival: destination side, approach-side cost, parked-car destination, closed last block | M | med | segment-id join (parking part) | `router.dart` dest branch, `Maneuvers`, `nav_controller.choose` | INFERRED on VERIFIED structures; host types VERIFIED | PRIOR R13, F1, G2 |
| 9 | N16 | Fetch `seglocstatus`/`status`/`modified_date`/`rwjurisdiction`; dead-end flag; staleness stamp | S | low | CWG trailing section | `fetch_centerline.py`, `build_road_graph.py`, `RoadSeg` | VERIFIED (V7) | new |
| 10 | N14 | Speed limit freshness, soft over-limit cue, camera-free school note | S | low-med | N16 for dates | `NavSession.speedLimitMph`, `_limitSign` | INFERRED; Sammy's Law context partly VERIFIED (titles) | PRIOR M5 |
| 11 | N17 | TalkBack live-region fix, haptic turn cues, large-type rules | S | low | maybe a vibration channel | `nav_screen` Semantics, new `NavHaptics` | VERIFIED current code; patterns INFERRED | PRIOR J4, R18 |
| 12 | N20 | On-device field-test instrumentation and replay (M1-M18) | S-M | low | N19 simulator | new `core/nav/trip_log.dart` (local only) | INFERRED | PRIOR section 4 |
| 13 | N08 | Alternatives engine with named profiles (no highways, no bridges, truck, scenic, fewest turns) and the "unavoidable" report | M-L | med | router off the UI isolate (PRIOR R5, H3) | `nav_controller.choose`, `conditions.dart` | INFERRED | PRIOR L1, L2, M4, NYE #12 |
| 14 | N12 | Local Knowledge Layer (community-curated, opt-in, penalty-only, gated) | M-L | med-high | segment-id join, N16, reviewers | new `core/nav/local_tips.dart`, preview card, Settings | INFERRED; mechanism and gates specified | new |
| 15 | N09 | Arrive-by / leave-by fixed point with time-dependent edge cost and buffers | S-M | low | time-dependent `when` (PRIOR E3), TrafficModel tz fix (R23) | `router._edgeTime`, `conditions.TrafficModel`, `nav_controller` | INFERRED | PRIOR G2, E3, NYE #17 |
| 16 | N11 | Route-constrained dead reckoning with sigma, tunnel horizon, estimated-position UI | M | med | watchdog in controller | `NavController`, `dead_reckoning.dart`, `NavSession.onPosition` | INFERRED on VERIFIED dead code | PRIOR C3, R22 |
| 17 | N15 | Glance budget and layout (type sizes, 2-line cap, then-line rule, End guard) | S | low | none | `nav_screen.dart` guidance card | VERIFIED sizes; targets INFERRED | PRIOR J2, J3, R21 |
| 18 | N19 | Test-drive (simulated navigation) mode | S-M | low | none | new `sim_driver.dart`, `NavController.start` | NF-7 VERIFIED | new (supports K1) |
| 19 | N18 | Android Auto navigation path: category decision, map-surface spike, Kotlin adapter, intents, notifications, cluster | L | high | N02/N03/N06/N19; owner decision on category; Play review | `android/.../auto/*`, manifest, `AutomotiveState` | requirements VERIFIED (V1-V6); one-service-two-categories and the Flutter map surface UNVERIFIED | PRIOR K1, tier 3 |
| 20 | N07 | Traffic-circle detection and phrasing (9 Bronx circle names) | S | low | N02 | `tools/nav/`, `Maneuvers` | VERIFIED count (V9) | new |

Why this order: items 1-6 change what the driver hears and sees at every manoeuvre and need no new data; 7-11 are small, safe, and fix visible rule violations or free data left on the table; 12 makes every later tuning measurable; 13-16 are the routing intelligence the owner asked for and need the router off the UI thread or the id join first; 17-20 are polish or blocked.

---

## 8. What cannot be done honestly with open data (state this in product copy)

- Lane-level guidance, "exit left lane", signal-aware "at the light" cues, per-intersection turn restrictions (PRIOR B1, tier ladder: about 2% of Bronx segments covered).
- Real-time incidents and live ETAs from other drivers (no free keyless feed; our own crowd feed needs a backend and k>=5 aggregation, NYE section 3).
- Camera locations (DOT publishes none).
- Whether a cut-through is faster right now, or whether it is blocked by double parking or a school line: only reviewer experience and our own field logs can say (N12).
- Private-street exclusion from the free centerline API (V7).
- Truck weight and width limits (free text, not enforced; `VehicleProfile` header, VERIFIED).

## 9. Notes for the main session (not repo edits)

- Corrections to existing docs worth making: PRIOR A3 says "parse `ET n`" (unsafe, V8); NAV_TIER_LADDER row "Named turn-by-turn ... English only" is stale against `NavStrings` (7 languages), per the same ladder's tier-2 row; the ladder's Android Auto row should add NF-3, NF-4, NF-6, NF-7, VC-1 and the map-surface issue (V5, section 4.2).
- Facts used from memory: only the project's rules (no spend, privacy-first, eye-comfort rule, "Android Auto first") given in the task and the repo docs; nothing else personal was needed.
- Per the stored preference that a PDF accompanies document deliverables, this file is Markdown only (the task asked for one report at this path); produce the PDF when the report is promoted into the canonical docs.
- Scratch parse used for the name statistics: `/tmp/audit/cwg.py` (outside the repo); live API queries were read-only GETs to `data.cityofnewyork.us` (no key) and fetches of developer.android.com, android.googlesource.com, project-osrm.org, and nyc.gov DCP metadata.
