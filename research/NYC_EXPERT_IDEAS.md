# New Yorker Expert Audit: ideas, concepts and recommendations

Five expert reviewers (street driver and operations, pedestrian/transit/micromobility, navigation product and routing, NYC open data and civic tech, everyday New Yorker and trust) audited the app on 2026-12-02. This document merges their reports into one ranked list. Full reports, with file and line references, data ids and per-idea effort, risk and confidence, are in `research/ideas_reports/`. Nothing here is built. Nothing has been run on a device. Items marked UNVERIFIED were not confirmed against a live source.

Rules every idea obeys: free, ungated, minimal-condition data only; no paid services (donations welcome); never the plate or summons datasets `nc67-uf89` and `qmh3-uvgq`; only anonymous k>=5 aggregates leave the phone; aggregates never carry plate, registration, vehicle or summons fields.

## 1. Fix first: where the app can mislead a New Yorker

Several reviewers found the same problems independently. These come before any new feature, because a wrong "safe to park" costs a person a ticket or a tow.

| # | Finding | Why it matters | Fix |
|---|---|---|---|
| F1 | An active construction permit becomes a hard "No stopping, may be towed" for the whole segment, all day (`rule_evaluator.dart` ~515-535). Found by three reviewers. About 12,500 Bronx permits are active; only about 2,200 are roadway or curb types. The ETL reads a `purpose` column that does not exist (live columns are `permittypedesc` and `permitpurposecomments`), and the street-name join attaches a permit to every segment on the street. | At least 8 in 10 of these findings are false. A false alarm trains people to ignore the real ones. | Classify by permit type, join by LION segment id, show as a soft "work permit nearby" finding. Hard findings come only from the closures feed (`i6b5-j7bu`) or a posted sign. |
| F2 | "Yes / Legal" shows whenever no rule fires, including blocks with unparsed or "verify on sign" signs, an unconfirmed street side, or an old pack. | "Legal" is a promise the data cannot keep. | Add an amber "Not sure: read the sign" state, rename to "No restriction found", show pack date under the verdict. |
| F3 | Plate lookup queries the banned dataset `nc67-uf89` (`nyc_open_data.dart:114-125`); plate watch and vault "check plate" depend on it. The ban is enforced only in the data pipeline. | Breaks the project's own data rule. | Owner decision: remove, or replace with a redirect to the city's own pages. Add a test that fails if a banned id appears in `lib/`. Fix the policy text in the same change. |
| F4 | With no hosted backend, alternate-side and snow alerts are never checked; silence looks like "all clear". | A missed suspension or snow rule is a ticket. | Show "alerts not checked" with a 311 link until a source exists. |
| F5 | Side-of-street guesses are invisible; alarms arm on a guess. | Wrong side means wrong rules. | Show both sides, confirm before arming. |
| F6 | Tapping Start discards the previewed route and reroutes from scratch (`nav_controller.dart` ~481, `nav_session.dart` ~107). "Use cheaper route" is silently lost and the origin can be stale. | The route on screen is not the route driven. | Start adopts the previewed plan. |
| F7 | The router assumes 70 mph for its straight-line estimate (`router.dart:74`); 89% of segments are posted 25 mph. ETA assumes posted speed with no signal delay. | Slow searches and optimistic ETAs. | Tighter heuristic, intersection-delay model, then correct with live speeds. |
| F8 | The nav preview waits on closures (6 s) and weather (two 6 s calls); up to about 18 s on a bad network. Each GPS fix triggers two redraws that re-send the whole route line. | Sluggish at the worst time (a subway dead zone, a tunnel mouth). | Show the preview first, load feeds in the background, cache them, throttle redraws. |
| F9 | Voice stops the previous prompt before each new one; no audio ducking. Pure white `#FFFFFF` remains at `nav_screen.dart:198` and `app_theme.dart:90`. | Cut-off directions; breaks the eye-comfort rule. | Priority queue and ducking; replace the white. |
| F10 | Machine-translated safety text has no native review; the Masterfile says six languages while the locale registry lists more. | A wrong translation of a parking rule is worse than English. | Show the original English sign text under every translated rule; reconcile the doc with the code. |
| F11 | Map matching ignores heading and has no forward-jump limit; the off-route threshold is 35 m; highways are penalised at reroute snap. | Cross Bronx, BQE and service roads will mis-match. | Heading- and continuity-aware matching. |
| F12 | Truck routing, `DeadReckoning` and `FixRate` are built but not called by the app. | Built value is not reaching users. | Wire or document as deferred. |

## 2. Corrections to our own documents (verified live 2026-12-02)

- MTA elevator and escalator outages (`nyct%2Fnyct_ene.json`) and service alerts returned HTTP 200 with no key. Masterfile 27.2 and 27.6 say a key is needed; that is wrong today. Subway, ACE, Metro-North and LIRR GTFS-RT also answered keyless, but that is observed behaviour, not a published promise. Bus real-time is documented as needing a key: do not build on it.
- NYC Open Data `kj7g-u4gp` (EV charging sessions) carries per-session driver identifiers. Add it to the do-not-use list with `nc67-uf89` and `qmh3-uvgq`.
- No open dataset publishes speed-camera or red-light-camera locations. DOT confirms the program (24/7, $50, ticketing above limit +10 mph) but publishes no locations. DOE school-zone layers are admission catchments, not safety zones. Do not search again.
- Film permits `tg4x-b46p` look current by update date but the latest start date is 2026-09-02. Open Streets `uiay-nctu` ends 2025-07-31. SweepNYC `c23c-uwsm` ends 2026-10-31 (probably seasonal). Rule: gate every layer on its latest business date, never its "updated" date.
- Right turn on red is illegal in NYC except at signed Staten Island intersections (311). The sources checked say nothing on left turn on red, so do not state a left-turn rule.
- The Hunts Point overnight truck-parking pilot is still listed by DOT (answers Masterfile 27.6).

## 3. Ranked master list: the strongest new ideas

Ranked by value to a New Yorker per unit of effort and risk. Sizes: S small, M medium, L large. "Data" says what is verified.

### Tier A: build next (high value, data confirmed, mostly S/M)
1. **Permit-type classification with soft/hard split** (F1). S-M. Data: `tqtj-sjs8` live; closures `i6b5-j7bu`.
2. **"Not sure: read the sign" verdict and pack date** (F2, F4, F5). S. No new data.
3. **Start adopts the preview; non-blocking cached feeds; redraw throttle** (F6, F8). S-M.
4. **Alternate-side morning card and adaptive move plan.** "Move by 8:30, here is the nearest legal spot for the next three days", keyed to the holiday calendar already bundled through 2027, with weather-linked caution and a plain statement that emergency suspensions are not covered until a source exists. M. Never blesses double parking: a "moving the car" helper is a reminder only.
5. **Events, parades and street-closure overlay** from `tvpp-9vvx` (severity from `street_closure_type`). "Parade or street fair tomorrow" is a top reason cars get towed. M. Gate on latest business date.
6. **Station-area all-day-legal curb search.** Park near a subway or Metro-North stop and know the rules for the whole workday. M. Needs the citywide transit pack (currently Bronx only).
7. **Elevator outage on the walk-to-station line**, plus live service alerts. Free MTA feeds; fetch whole-system files and filter on the phone so the MTA never learns your station. M.
8. **Tow flow done right.** The correct pound by borough (Bronx: 2444 Exterior St, Mon-Fri 8a-8p, Sat 8a-3p; all pounds closed on the six major holidays; the NYPD page lists no Manhattan or Staten Island pound, so the app must not guess). "Towed or did I forget" triage, two-photo evidence. S-M. Uses only the user's own plate on the device, with consent, and not the banned dataset.
9. **Flood-prone curb flag** (stormwater maps `9i7c-xyvv`) with NWS flash-flood and coastal-flood triggers, FloodNet events, hurricane zone prompt. M. Unique life-and-property value.
10. **Truck-route-aware routing** (`jjja-shxy`, 5,952 Bronx segments) with parkway commercial-ban and bridge-strike warnings (`jdn9-td9w`). The truck module exists; wire it. M. "Commercial" is undefined by DOT for vans and pickups, so label it a caution.
11. **Free-bridge-first crossing chooser** with per-crossing typical load from MTA hourly counts (`ebfx-2m7v`). Typical load, not live delay. M.
12. **Trust layer: "why this route".** Four-way compare (fastest, no toll, fewest turns, parking-friendly) with one plain sentence each. M.
13. **Trust-first onboarding.** A short screen of what the app never collects; replace jargon missions and the 16-control tour. S.
14. **Congestion toll card** using the official geofence (`srxy-5nxn`, UNVERIFIED contents), shown with the real rates already in `tolls.json`. S-M.
15. **Voice that sounds like New York.** Priority queue, ducking, block-count phrasing ("in three blocks": mean Bronx block is 101 m), avenue/street grid phrasing, exit numbers from ramp names (363 ramps carry `ET n`; meaning of `ET`/`EN` UNVERIFIED). M.

### Tier B: strong, needs groundwork
16. **Park-then-walk optimizer and arrive-then-circle cost.** Drive to where parking is likely using the app's own ticket risk and segment data, then walk. Needs a join first: the road graph carries no LION id while packs key on a string segment id. M-L.
17. **Leave-by alarm chained with alternate-side and transit schedules.** M.
18. **Park-and-ride versus congestion toll planner.** Station lots, fares and toll side by side. Current fares and station-lot lists beyond Woodlawn UNVERIFIED. M.
19. **Citi Bike at the exit.** GBFS 2.3 is keyless, 60 s refresh, about 1 MB per poll. Lyft terms not read. M.
20. **Verified pedestrian-bridge allowlist with golden-route tests.** `walkable()` decides bridge access by name today. First release test: walk Bronx to Queens and Harlem to Bronx and confirm no vehicle-only roadway. S-M.
21. **Walking profiles** (stroller, wheelchair, older adult, crutch) and step-free routing. Blocked by data: `nyc_walk.cwg` has no sidewalks, crossings or ramps, and `rw_type 7` mixes step streets with paths. Curb-ramp data `ufzp-rrqu` (217,679 ramps) was last updated October 2021 and does not show ADA compliance. M-L.
22. **Live traffic speeds into ETA** (`i4gi-tjb9`; only 24 Bronx links reported recently, 283 of 875 recent links report no reading). Honest ETA from absolute speeds plus an intersection-delay model. M.
23. **311 blockface friction notes** (`erm2-nwe9`, cells under 5 suppressed): missing sign, broken meter. Also feeds the "verify on sign" list. M.
24. **Crash hot-spot chip** at segment level (`h9gi-nx95`; 9,495 recent crashes have a null borough, so join by geometry, not name). M.
25. **Garage fallback** from licensed garages (`w7w3-xahh`, Bronx lat/lon and capacity; no prices or live availability anywhere). S-M.
26. **Night mode and shift-worker mode.** Move-by alarms exempt from quiet hours. S-M.
27. **Visiting plan.** "Where can I park near this address tonight, and until when." M.
28. **Saved places, commute reminders and a text-message ETA share** with no account. S-M.
29. **Fold 5 two-pane and flex layouts, widgets, shortcuts.** The owner's phone. M.
30. **Ticket check and violation-code decoder** using sign data and plain language. No odds. M.

### Tier C: later or blocked
- **Android Auto NAVIGATION category** (needs `NavigationManager`, `NAVIGATION_TEMPLATES`, ducked audio; whether one service can declare POI and NAVIGATION is UNVERIFIED) and CarPlay (Apple entitlement, developer account is the owner's cost).
- **Lane guidance and landmark cues:** no free per-lane data; landmarks wait on the OSM licence decision.
- **Citywide transit and parking packs** for the other boroughs need delivery (GitHub Releases, owner decision) and per-borough ETL.
- **Crowd lines** ("spot free now", "ASP moved", block-clear signals at k>=5): the differentiator, but inactive until a backend and attestation exist. Build the data model and tests first.
- **EV charger layer** (`bpkx-gmh7`, locations only, no availability), **public restrooms** (`i7jb-7jku`), **parking meter rate zones** (`f72k-2u3b`), **pavement ratings**, **pedestrian plazas**, **SweepNYC broom-passed overlay** (informational only; keeps the sweeper-myth lock).
- **Emergency or weather alternate-side suspension banner:** no machine-readable feed; DOT posts one HTML press release per suspension. Needs a backend scrape (medium confidence).

## 4. Do not build

- Crime-score or "safe route" ranking: ethical and data risks. Offer physical-environment night preferences and a share-my-walk message through the OS share sheet instead.
- Bus real-time on a key the MTA says is required.
- Park Smart: no confirmed active Bronx program.
- School-camera map: no locations are published; do not infer them from admission catchments.
- Crash persons and vehicles tables, municipal EV session tables (`kj7g-u4gp`): carry person or vehicle fields.
- Gated sources: DOT live cameras (emailed agreement), 511NY (key), the 311 alternate-side API (key), AFDC direct API (key).
- Anything that implies a double-parked car is fine, or shows ticket "odds".
- NYC Ferry data (vague, revocable terms); prefer the Staten Island Ferry GTFS (NYC DOT).

## 5. Themes a New Yorker would feel

1. **Honesty before cleverness.** "Not sure" beats a confident wrong answer.
2. **The week, not the moment.** Alternate-side, events and weather change what is legal tomorrow; plan around that.
3. **Door to door.** Most trips end on foot or on a train: park, walk, ride.
4. **Local voice.** Blocks, avenues, uptown/downtown, the real pound, the real holidays.
5. **Works underground.** Offline-first, dead-reckoning through tunnels, cached feeds with their age shown.
6. **Private by construction.** Feeds are fetched whole and filtered on the phone; only k>=5 aggregates ever leave.

## 6. Data-quality traps

Name joins between datasets are unreliable; join on LION segment id or geometry. Check each layer's latest business date. `speed` in the DOT feed is a text column. `sh4i-rsb8` (snow priority) was last updated 2024-02-06 and its `borough` is a DSNY district. Coverage is Bronx-only for transit today.

## 7. Owner decisions this list needs

- Plate lookup: remove, or replace with a redirect (F3).
- GitHub Releases as the free pack host, so citywide transit and parking packs can ship.
- Whether to build a backend (free tier only) for crowd lines and emergency suspensions, or stay backend-free and say so.
- OSM/ODbL decision (landmarks, richer routing data).
- Apple developer account and CarPlay entitlement ($99 is the owner's to pay).
- Donation link URL.

## 8. Suggested first sprint

Fix F1 to F6 and F9 (all small to medium, all trust-critical), correct Masterfile 27.2/27.6, add the banned-id test, then ship the alternate-side card, events overlay and station-area curb search. Everything is unreleased until a device test.
