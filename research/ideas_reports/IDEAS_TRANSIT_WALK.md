# Bronx CurbWatch: transit, walking and micromobility idea audit

Lens: a New Yorker who walks, rides subway/bus/ferry/Metro-North/LIRR/PATH, bikes (Citi Bike, e-bikes) and chains modes ("park, then subway to Manhattan").
Audit date: 2026-12-02. Read-only: no repo file was edited. Sources read: `docs/MASTERFILE.md` (sections 26-28, 31-35), `mobile/lib/core/{nav,transit,l10n}`, `features/nav/nav_controller.dart`, `tools/nav/build_road_graph.py`.
Confidence tags: **LIVE** = I fetched it today from this sandbox and saw real data; **DOC** = found on an official/catalog page but not fetched as data; **PLAUSIBLE** = consistent with what I saw, not tested; **UNVERIFIED** = from memory or inference, check before building.

---------------------------------------------------------------------------------------------------

## 1. Facts verified today (these change some Masterfile statements)

| # | Claim tested | Result | Tag |
|---|---|---|---|
| F1 | MTA subway GTFS-RT needs a key | `api-endpoint.mta.info/Dataservice/mtagtfsfeeds/nyct%2Fgtfs` (1-7,S) returned HTTP 200 protobuf with no key or header (184 KB). `nyct%2Fgtfs-ace` also 200 (112 KB). The mta.info/developers page says an account and key are required **for bus real-time only** and says nothing about keys for subway/rail/alerts, so keyless access is observed behaviour, not a published guarantee | LIVE + DOC |
| F2 | Service alerts need a key (Masterfile 27.6 listed this as unverified) | `camsys%2Fsubway-alerts.json` 200 (885 KB), `camsys%2Fbus-alerts.json` 200 (369 KB), `camsys%2Fall-alerts.json` 200 (1.3 MB). JSON, no key | LIVE |
| F3 | Elevator/escalator outage feeds need an api.mta.info account (Masterfile 27.2 said so) | `nyct%2Fnyct_ene.json` returned 200 with 235 current/upcoming outage records, fields: station, trainno, equipment, equipmenttype (EL/ES), serving, ADA, outagedate, estimatedreturntoservice, reason, isupcomingoutage, ismaintenanceoutage. `nyct%2Fnyct_ene_equipments.json` (644 KB) lists all equipment with `elevatorsgtfsstopid` (e.g. L06) and `elevatormrn`. No key. **The Masterfile is wrong on this today; it needs correcting** | LIVE |
| F4 | LIRR / Metro-North real time | `lirr%2Fgtfs-lirr` and `mnr%2Fgtfs-mnr` both 200, no key (65 KB / 135 KB) | LIVE |
| F5 | Bus real time (SIRI / GTFS-RT) | `gtfsrt.prod.obanyc.com/vehiclePositions` returned 200 (332 KB) with no key in one test, although the MTA page says an account and key are required. Treat as "may stop working or be rate-limited"; do not ship a bus feature on it, and never embed a key | LIVE (single request) + DOC |
| F6 | Citi Bike GBFS | `gbfs.citibikenyc.com/gbfs/gbfs.json` 200; GBFS 2.3 at `gbfs.lyft.com/gbfs/2.3/bkn/en/` : `station_information.json` (801 KB, name, lat, lon, capacity, `rental_uris`), `station_status.json` (1.08 MB, bikes, docks, per-type `vehicle_types_available` so e-bike counts exist), `system_information.json` (ttl 60 s). Keyless. Licence/terms of the Lyft data page not read | LIVE (terms UNVERIFIED) |
| F7 | Subway static data | `gtfs_subway.zip` 5.6 MB on rrgtfsfeeds.s3.amazonaws.com, 200. `data.ny.gov` `39hk-dx4f` (stations, has `structure` = Elevated/Subway/etc.), `6yjv-fk7g` (station amenities with lat/lon, monthly, elevators/escalators) respond | LIVE |
| F8 | Curb cuts | NYC Open Data `ufzp-rrqu` "Pedestrian Ramp Locations": 217,679 rows, fields include `ramp_running_slope_total`, `ramp_cross_slope`, `ramp_width`, `lnd_*` landing dims, `curb_reveal`, `dws_conditions` (detectable warning surface), `ponding`, `obstacles_ramp`, `obstacles_landing`. Metadata `rowsUpdatedAt` = Oct 2021 (old). Description says measurements do **not** indicate ADA compliance. `e7gc-ub6z` (187,790 rows) is a different, newer layer: the row I saw has `street_nam`, `street_n_1`, `construc_2` and no slope fields, so it looks like a construction/status layer, not measurements | LIVE |
| F9 | Accessible Pedestrian Signals (audible/vibrotactile crossings) | `de3m-c5p4`, point layer with location, `date_insta`, council/community district. Catalog says last updated 2026-11-19. Coverage is the DOT installed set (a minority of signalised crossings) | LIVE + DOC |
| F10 | Ferries | NYC Ferry publishes GTFS static (`nycferry.connexionz.net/rtt/public/resource/gtfs.zip`), GTFS-RT alerts and trip updates on its Developer Tools page. Page does not say whether a key is needed. Terms grant a **revocable, non-transferable right "to test, design and support your products"**: licensing is vaguer than the MTA's. Staten Island Ferry schedule GTFS is on catalog.data.gov (NYC DOT). One connexionz URL I tried returned a 302, so the endpoints move | DOC |
| F11 | Bike routes | `mzxg-pwib` (NYC DOT bicycle routes, LION-segment keyed, has `status`, facility fields) responds. Masterfile 32 says a Bronx cut is already secured | LIVE |
| F12 | Weather | `api.weather.gov` responds; already used by `LiveFeeds.weather()` | LIVE |
| F13 | MTA branding/terms | "Our data feeds are free to use." MTA logos, maps, symbols need a licence (no fee for free public apps). Terms page: `mta.info/developers/terms-and-conditions` (not read) | DOC |
| F14 | Sidewalk width, crosswalk, street-light datasets | Masterfile 31 says none exist as ready datasets. `52n9-sdep` planimetric sidewalk polygons exist, so width can be **derived**, not downloaded. I did not re-verify | DOC (Masterfile) |

Not verified at all: PATH real-time (only unofficial third-party JSON is known to me, so I do not propose it), Roosevelt Island Tram data, MNR/LIRR/SIR station parking lot lists, MTA fares in machine-readable form (fares are not in GTFS; they must be a dated static table), NYC cooling-centre and drinking-fountain datasets.

---------------------------------------------------------------------------------------------------

## 2. What the app has today and where the gaps are (from the code)

- **Transit pack** (`core/transit/*`, `bronx_transit.db`, 1.04 MB): stations (subway/SIR/Metro-North, ADA 0/1/2), entrances with entry/exit flags, bus stops, bus lanes, camera routes. `TransitContext.compute` returns notes only and never touches a verdict. **It is Bronx-only.** The citywide Walk graph and the five parking packs are bigger than the transit pack, so every idea below that is "citywide" needs the pack ETL (`backend/etl/build_transit_pack.py`) run per borough first.
- **Walking graph** `nyc_walk.cwg`: 108,079 segments built from LION centerline (`tools/nav/build_road_graph.py`), six components, Staten Island separate. Router: 1.34 m/s, junction waits, `rwType == 7` costs x1.5 (`NavData._walkFactor`).
- **Gaps in the walking graph that matter to every accessible/profile idea:**
  1. It is a *centerline* graph. There is no sidewalk, no crosswalk, no curb ramp, no signal. "Crossing the street" is a free turn at a node.
  2. `rw_type 7` mixes "step street" and "pedestrian path" (the build script comment says so). All of it gets x1.5, so a flat pedestrian plaza is penalised and a 90-step staircase is not excluded. Stairs-or-not is not a property of the graph today.
  3. Ferry routes (rw 14) are dropped, which is why Staten Island is its own component. Any ferry/transit hop is therefore an *edge the app has to add*, not something it can discover.
  4. `walkable()` keeps every `rw_type 3` bridge not on the `VEHICLE_ONLY_NAMES` list, and a bridge with `NV` or a PED/BIKE/PATH word in its name. **Audit test to run before release:** route on foot from Hunts Point to Queens and from Harlem to the Bronx and confirm the path uses only Triborough/RFK ped path, Willis Ave, Third Ave, Macombs Dam, Washington, University Heights etc. and never a vehicle-only roadway. The name list is a heuristic, and "THROGS" "WHITESTONE" "VERRAZZANO" are excluded by name only.
  5. Walk estimate and "leave-by" use fixed 1.34 m/s: no stroller/wheelchair/older-adult speed, no hill penalty, no light-wait model beyond a junction constant.
- **Alarms** (`core/notifications/alarm_scheduler.dart`) already plan ASP-aware alarms; `leave-by` is text only (Masterfile 26.2). Nothing reads a transit schedule.
- **Live feeds** (`core/nav/live_feeds.dart`) are two JSON GETs (closures, NWS weather) with a 6 s timeout and a User-Agent. A natural home for a third and fourth feed.
- **Locales**: en, Simple English, es, zh-Hans, zh-Hant, fr, ru, ko, ar, pl, it, ur, bn, ht, yi. That is a strong base for multilingual wayfinding. The nav voice/strings layer (`nav_strings.dart`, `NavText`) is where transit phrases would go.
- **Screen reader**: nav screen uses `Semantics(liveRegion: true)` in places; no step-by-step accessible walk instructions for the Walk screen were found in `features/nav` (`grep` hits only the speed sign and one live region). Masterfile 26.2 calls it "partial".

---------------------------------------------------------------------------------------------------

## 3. Privacy and sourcing ground rules for this list

1. Public feeds are fetched as **whole-system files**, never per-user queries. A subway alerts file, the Citi Bike status file and the elevator file are identical for every user, so the MTA/Lyft cannot learn which station you care about. Filter on the phone. This is the single most important rule and it is cheap.
2. Static datasets ship in signed packs (existing pack machinery), not fetched per query.
3. No plate, no summons, no ticket-location data. Nothing below needs any.
4. Anything leaving the phone must be an anonymous k >= 5 aggregate (for example "this elevator reported broken by 5+ users"). I propose only one such item (idea A5). Everything else is zero upload.
5. No paid service, no account, no embedded key. Where a source may need a key later (bus real time, ferry), the idea is marked and given a no-key fallback.
6. Do not use MTA bullets/logos without the MTA licence. Draw lines in the app's own colours with text labels (Masterfile 27.3 already says this).

---------------------------------------------------------------------------------------------------

## 4. Ideas

Format per idea: **Gain** / **Hooks** / **Data** / **Effort** (S under 3 days, M about 1-2 weeks, L over 2 weeks, including ETL and tests) / **Privacy** / **Confidence**.

### A. Live transit and accessibility

**A1. Service alerts on "my station" and "my line" (alert chip)**
- Gain: before you park and walk to the 4 train, you see "4 trains skipping stops, planned work, Sat/Sun" or "express buses detouring" in one line. Weekend service changes are the largest source of "I parked for the train and it was not running" in the Bronx.
- Hooks: `LiveFeeds` (new `transitAlerts()`), `TransitContext.compute` (add an alert note per nearest station's routes), arrival plan, zone tap sheet. Match alert `informed_entity` route_id/stop_id to `TransitStation.routes` and the GTFS stop id (needs `gtfs_stop_id` added to pack rows; the pack has `complex_id` today).
- Data: `camsys/subway-alerts.json` (F2), `camsys/bus-alerts.json`; also GTFS-RT `service-alerts` protobuf. Whole-file fetch, filter locally, 885 KB uncompressed, so honour HTTP ETag/gzip and refresh no more than once per 2 minutes.
- Effort: M. Alerts include free text, `active_period` windows, and translations; the fiddly part is picking the right alert (current vs future) and not misleading users.
- Privacy: none (whole-file GET).
- Confidence: high (LIVE). Risk: access is keyless today but undocumented for alerts (F1); label "may not be real time", show the feed timestamp, and degrade silently to the static note.

**A2. Elevator/escalator outage warning on the walk-to-station line (accessibility)**
- Gain: a wheelchair, stroller, crutch or heavy-bag rider sees "Elevator EL307 out until 6 am; next step-free entrance 700 m" *before* leaving the car. This is real, current, and is the thing NYC accessibility advocates complain about most.
- Hooks: `TransitStation.ada` (static) + new `ElevatorStatus` joined by GTFS stop id / MRN; `TransitContext` notes; the Walk screen's destination card; "Guide me to the car" return trip (a broken elevator at the station you will return to is a night-time trap).
- Data: `nyct_ene.json` (current/upcoming outages, F3) and `nyct_ene_equipments.json` (all equipment, with `elevatorsgtfsstopid` and `elevatormrn`). Static join to `data.ny.gov 6yjv-fk7g` amenities (lat/lon per elevator, `station_mrn`) gives elevator locations, so the app can say *which* entrance is affected. `serving` is free text ("E 14 St and Avenue A (SW corner) to Canarsie-bound platform"), good for display, not geometry. Non-NYCT (LIRR/Metro-North) equipment appears flagged `nonNYCT`.
- Effort: M for station-level, L for entrance-level (needs the amenity-to-entrance mapping, which I did not verify; `amenity_id` vs `equipmentno` equality is UNVERIFIED).
- Privacy: none.
- Confidence: high for outages (LIVE). Medium for per-entrance geometry.
- Honest caveat: ADA station flags in the pack (0/1/2) say "has an elevator", not "elevator working today". Today the UI can only say "step-free" for a station with an elevator that may be out. **Showing the static flag without the live outage is a mild accuracy hazard; ship A2 with or before any "accessible" wording.**

**A3. "Next trains" at the nearest station (lightweight real time)**
- Gain: "next 4 uptown in 3, 9, 14 min" beside "6 min walk to the station" turns the existing nearest-station note into a go/no-go decision. People in the Bronx time their leave-by to a train, not to a clock.
- Hooks: `TransitContext` note, arrival plan, leave-by alarm (see D2), Android Auto parked-car screen.
- Data: subway GTFS-RT trip updates (F1). Feeds are split by line group (1-7+S in base; `-ace`, `-bdfm`, `-g`, `-jz`, `-l`, `-nqrw`, `-si` by naming convention, only base and ace verified). Protobuf: needs the NYCT extension proto, parse with the `gtfs-realtime-bindings` Dart package (a new dependency; check licence and size). 184 KB per base poll.
- Effort: L (protobuf, stop-id and direction mapping, platform offsets, stale detection).
- Privacy: whole-file GET only, but the user's *choice of feed file* (which line groups they fetch) hints at area. Mitigate by fetching all groups for the borough, or only on user tap.
- Confidence: medium-high (data LIVE; parsing untested). Honest caveat: arrival predictions are estimates; never present them as guaranteed.

**A4. Metro-North and LIRR departures for park-and-ride (see B1)**
- Gain: Co-op City / Throgs Neck / Pelham Bay folks driving to a Metro-North station see the *next train* and the last-train warning, which is the failure mode of park-and-ride.
- Data: `mnr/gtfs-mnr`, `lirr/gtfs-lirr` (F4), static `gtfsmnr.zip`/`gtfslirr.zip`. Metro-North/LIRR use the MTARR extension.
- Effort: L. Confidence: medium (LIVE feeds; scheduling logic not tested).
- Privacy: none.

**A5. Crowd-confirmed broken elevator/entrance ("tap if closed") with k >= 5 aggregation**
- Gain: official outage feeds lag and miss "entrance closed for construction/gate locked at night".
- Hooks: a one-tap report from the transit sheet; a local rule that the shared state appears only after 5 distinct anonymous reporters in a 24 h window. Reports carry only (equipment id, hour bucket), no location trace, no device id.
- Data: our own, via the existing sync path; **needs a server**, which the project's no-backend stance resists. Mark L and optional; skip unless the owner approves a minimal aggregation endpoint.
- Privacy: medium if implemented loosely, low if k >= 5 enforced server-side and in a unit test. Not recommended for v1.
- Confidence: n/a (design).

**A6. Alert-aware "weekend rider" banner**
- Gain: Saturday morning, before parking near the 6: "Planned work: 6 not running north of Parkchester Sat 6 am-Mon 5 am".
- Same data as A1; differs in presentation (a dated banner on the map, not a per-spot note). Effort S on top of A1. Confidence high.

### B. Park-and-ride and "park then subway"

**B1. Park-and-ride planner: cost and time vs driving into the zone**
- Gain: "Drive to Pelham Bay Park, park, ride the 6 to Midtown: 58 min door to door, $3.00 fare + parking; versus drive in: 38 min + $9.00 congestion toll + $30-60 garage". New Yorkers do this arithmetic constantly; no map app does it with real curb rules.
- Hooks: existing `Router` + `tolls.dart` (congestion toll: $9.00 peak E-ZPass, $13.50 by mail, peak 5 am-9 pm weekdays and 9 am-9 pm weekends, per Masterfile 35), `TransitContext` (station walk time), `LiveConditions` rush multipliers, a new `ParkRidePlan` pure class. Compare three options: drive to destination, drive to station + ride, drive to station + ride + bike.
- Data: toll rates already in `tolls.dart` (re-read agency pages each release, as the Masterfile says). Subway/Metro-North scheduled run times from static GTFS (summarise to median run time between station pairs in the pack; do not ship the full GTFS). **Fares are not machine-readable in GTFS: use a dated static table with a verify date** (subway base fare must be re-checked against mta.info; I did not verify the current figure and I wrote $3.00 above only as an example).
- Effort: L. Needs a station-to-Manhattan time table (ETL from GTFS) and the ranking UI.
- Privacy: none.
- Confidence: medium. The inputs exist; the credibility depends on stating assumptions (no live traffic, scheduled run time). Honest limit: the app has no live traffic (Masterfile 26.1), so "drive time" is a rush-hour multiplier estimate.
- Gap: park-and-ride *lots* are mostly outside the data we have. Masterfile 27.2 notes the Bronx has almost no station lots (Woodlawn has a small one). In practice the unique value here is **curb parking near a station**, not lots (B2).

**B2. "Where to park near this station": all-day-legal curb search with rules and a safe-until time**
- Gain: this is CurbWatch's actual edge: "streets within 10 min walk of Pelham Bay Park station where you can legally leave the car until 7:30 pm today, no meter, no ASP tomorrow morning". Other apps show garages; none evaluate unmetered/ASP/hydrant/bus-stop rules at the curb for a commuter.
- Hooks: `StationSearch` seeds the existing ranker (`engine/`), `TransitContext` supplies the walk to the *entrance* (not station centre), arrival plan filters to "stays legal for >= 10 h (workday) or overnight". Add a "commuter" profile that penalises meters (typical 1-4 h limits), "No parking 7-9 am" rules and routes with ASP in the next 24 h.
- Data: existing parking packs and transit pack. Entrances `i9wp-a4ja` already in the pack. ASP calendar already synced (`backend/etl/sync_asp_calendar.py`).
- Effort: M (mostly ranker params and UI; engine exists).
- Privacy: none.
- Confidence: high that data exists. Honest caveat: sign parser covers most but not all signs (L9: 2.5% of Bronx blocks have a verify-on-sign sign). Show "verify on sign" prominently. Neighbourhood residential permit zones are not a thing in most of NYC, but **"no parking except"/school/hospital zones near stations are**; those need the unparsed-sign warning.

**B3. Station catchment: "where do people park for this station"**
- Gain: show the 400/800/1200 m walking catchment as an isochrone (real walking-graph time, not radius). Today the radius filter is straight-line.
- Hooks: `RoadGraph` Dijkstra from entrances on the walking graph (`NavData.loadWalking`), draw a filled polygon. The transit "radius" setting (400/800/1200 m) swaps to "5/10/15 min walk".
- Data: existing. Effort: M. Privacy: none. Confidence: high.

**B4. Last-train / last-bus return-leg check ("don't get stranded")**
- Gain: you parked in Riverdale and went to Manhattan. At 11 pm it tells you the last 1 train, the walk from the station, and whether the walk home is lit (see H) or the car's block has ASP at 8 am tomorrow.
- Hooks: tie to the existing parked-car record in the vault (`parking record`), notification at departure time, GTFS static last departures table in the pack.
- Data: static GTFS (last departures per station), alerts feed.
- Effort: M-L. Privacy: none (all on-device). Confidence: medium.

**B5. Park-edge-and-bike hybrid**
- Gain: park free at the city edge (Throgs Neck / Co-op City), take Citi Bike across Manhattan; or park, bike on a greenway. See G1.
- Effort: M on top of G1/B1. Confidence: medium.

### C. Wayfinding at the station (entrance level)

**C1. Entrance-level walk and "which entrance"**
- Gain: many Bronx complexes have 4-10 entrances several blocks apart (Fordham, 149 St-Grand Concourse, Hunts Point, Parkchester). "Use the entrance on the south-west corner, step-free" saves minutes and avoids walking round the block.
- Hooks: pack already has entrances with entry/exit flags; the Walk screen routes to a *point*. Add `target = entrance`. Compare walk time to each entrance and choose by (a) time (b) step-free (needs the elevator join, A2) (c) entry-allowed.
- Data: `i9wp-a4ja` entrances (in pack), `6yjv-fk7g` amenities (elevators/escalators location).
- Effort: S-M. Privacy: none. Confidence: high.
- Caveat: entrance flags (`entry`, `exit`) are from MTA data; exit-only gates exist; the pack handles it.

**C2. In-station orientation text (platform/direction labels)**
- Gain: "Take the stairs to the Manhattan-bound platform" requires `north_direction_label`/`south_direction_label` (present in `39hk-dx4f`, F7: `north_direction_label: "Last Stop"` etc.).
- Effort: S as a text label. Confidence: high. Do not draw in-station maps (no data).

**C3. Underground "last 30 m" for the walk back**
- Gain: GPS dies in stations; dead reckoning exists (`dead_reckoning.dart`). On exit, the app re-acquires and re-orients the compass arrow.
- Hooks: `NavSession` re-anchors on fix; show "Signal lost, walking towards the car" message instead of freezing.
- Effort: S-M. Privacy: none. Confidence: medium (device behaviour unmeasured; Masterfile says nothing here has been device-tested).

### D. Time: alarms, leave-by, transfers

**D1. Walking time that matches the person**
- Gain: current estimate is flat 1.34 m/s. Add profiles: stroller (slower on stairs and kerbs, avoids steps), wheelchair (no stairs, no x1.5 mixed paths, kerb ramp required), crutches/older adult (about 0.8-1.0 m/s, rests), jogger. Time to the station gets credible.
- Hooks: `NavData.walking` router `timeFactor`, `TurnCosts`, vehicle-profile pattern in `vehicle_profile.dart` (used for trucks) is the right template for a `PedestrianProfile`.
- Data: none needed for speed profiles. Step-free needs E1/E2.
- Effort: S for speeds; M with step-free. Privacy: none (profile stays local). Confidence: high.
- Honest caveat: speeds are estimates; use ranges ("about 11-14 min"), never "exactly".

**D2. Leave-by that chains walk + station + train**
- Gain: "Leave the car by 8:12 to catch the 8:31 4 train" and the existing ASP alarm still fires. Today leave-by is text only (Masterfile 26.2).
- Hooks: `alarm_scheduler.dart` (`PlannedAlarm`, `AlarmKind`) new kind `transitLeaveBy`; reads A3/A4 predicted or scheduled departure, subtracts walk-to-entrance, platform wait buffer. Re-plan if alerts (A1) change.
- Data: static GTFS stop_times summary per station (a "departures by hour" table in the pack) with live override.
- Effort: M. Privacy: none. Confidence: medium (scheduling logic is new and must be tested around DST, late-night service, holidays).

**D3. Transfer-time estimate (subway-subway, subway-bus)**
- Gain: "2 Av to Hunts Point via 125 St: transfer about 6 min" so a park-and-ride plan is honest about the slow leg.
- Data: GTFS `transfers.txt` (min_transfer_time) in the static zip; I did not extract it today (UNVERIFIED that every complex has a value). Fallback: constant by complex type.
- Effort: M. Privacy: none. Confidence: medium.

**D4. "ASP tomorrow + train tomorrow" combined morning plan**
- Gain: "Move the car by 8:30 (ASP 8:30-10) *and* your 8:45 train needs you out by 8:15: do both at 8:10." Unique to this app.
- Effort: S on top of D2. Confidence: high.

### E. Accessible walking

**E1. Curb-cut-aware routing (step-free, with honest limits)**
- Gain: a wheelchair user or a parent with a stroller avoids corners with no ramp or an obstructed ramp.
- Hooks: needs the **sidewalk/crossing graph** (gap 2.1), not the centerline graph. Without it, the safest feature is *node-level*: each junction node gets a ramp-presence score; routing penalises nodes whose nearest corner has no ramp record; edges with `rwType 7` and known steps are excluded.
- Data: `ufzp-rrqu` (217,679 ramps, slope/width/obstacle fields, but **dated Oct 2021**, F8) joined by `cornerid` to LION nodes (`cornerid` is a LION-style key; the join was not tested, UNVERIFIED). Newer layer `e7gc-ub6z` (187,790 rows) looks like construction status, not measurements; read its field list before relying on it.
- Honesty: DOT states measurements do not equal ADA compliance; the data is four years old; missing ramp may be a data gap. UI must say "ramp recorded at this corner" never "accessible route". Never promise accessibility.
- Effort: L (join + node-level scoring + UI + tests). Privacy: none. Confidence: medium (data exists; fit untested).

**E2. Stairs, steps and "step street" flagging**
- Gain: avoid the Bronx hill streets with stairs (Riverdale, Fordham Heights, Highbridge, Inwood-adjacent). Stair-averse users and stroller users want "no stairs" as a hard filter.
- Hooks: split `rw_type 7` into step vs path in `build_road_graph.py` (needs the LION field `feature_typ` or street-name pattern; not verified). Add a `hasSteps` bit to the `.cwg` (format change, version bump).
- Data: LION rw_type 7 only. No NYC dataset with stair counts that I could find (the Masterfile reached the same conclusion for city data). OSM `highway=steps` with `step_count` is the alternative; OSM share-alike licence is an open owner decision (Masterfile 35).
- Effort: M. Privacy: none. Confidence: low-medium; **do not claim stair-free routing until a test on 20 known staircases passes.**

**E3. Sidewalk width / pinch points (strollers, wheelchairs, crowds)**
- Gain: flag blocks with narrow sidewalks (< 1.5 m), scaffolding sheds, and sidewalk cafés that pinch the path.
- Data: derive from planimetric sidewalk polygons `52n9-sdep` (width via medial-axis; heavy ETL, 2024-04 vintage per Masterfile 34), sidewalk sheds from DOB data already in the pack, street trees.
- Effort: L. Privacy: none. Confidence: low-medium (derived, noisy). Flag as "estimated".

**E4. Accessible crossings: APS + leading pedestrian intervals**
- Gain: blind/low-vision users prefer crossings with audible/vibrotactile signals; everyone benefits from LPIs (walk signal head start before turning cars).
- Data: APS `de3m-c5p4` (LIVE, updated 2026-11-19). LPI and Barnes Dance (exclusive pedestrian phase) layers exist on the data.gov catalog (DOC; IDs not captured here, verify). These are *signalised intersection* points, so a path that crosses at them gains a score.
- Effort: M. Privacy: none. Confidence: medium-high for APS, medium for LPI.

**E5. Accessible-vehicle "park near the elevator station"**
- Gain: park-and-ride for disabled riders: "nearest step-free station, plus your car's block", rather than the nearest station.
- Hooks: B2 filtered to `ada == 1` stations with no active outage (A2). Disability placard rules: never relax bus stop/hydrant rules (Masterfile 27.2).
- Effort: S on top of A2/B2. Confidence: high.

### F. Weather-aware walking

**F1. Shade and sun (heat) aware routing**
- Gain: July afternoon walk back to the car: prefer north-side shade, tree-lined blocks, elevated-train shadows. New Yorkers plan around shade on hot days.
- Hooks: sun position + building footprints/heights already researched (`research/real_map_lab/` has real sun and shadows; Masterfile 31). Street trees (current tree points secured). Subway `structure = Elevated` gives el-line shade/rain cover for free.
- Data: footprints and building elevation (secured, Masterfile 32), street trees (secured). Heat warnings: NWS alerts API (keyless, used by `LiveFeeds`).
- Effort: L for real shade; S for "tree count per 100 m" proxy. Privacy: none. Confidence: medium (data present, no shade validation).

**F2. Rain-aware walking: covered stretches**
- Gain: "Raining: 62% of the walk is under cover (scaffold sheds, el tracks, awnings)". People route to the station under the elevated 4/6/2/5 tracks.
- Data: sidewalk sheds (DOB, in pack per Masterfile 26.1), elevated stations/lines from `39hk-dx4f` `structure`, NWS hourly (exists). Awnings are not in any dataset I know.
- Effort: M. Privacy: none. Confidence: medium.

**F3. Cold/ice caution**
- Gain: snow-priority routes (already used for driving) flag walking hazards; "street not plowed yet" messages. NYC sidewalk snow duty is on the property owner (the rule I know; UNVERIFIED in current law, do not state without checking).
- Effort: S. Confidence: low-medium.

**F4. Heat refuge: cooling centres, drinking fountains, parks**
- Data: NYC cooling-centre list and Parks fountain datasets exist in some form (UNVERIFIED IDs). Verify before listing.
- Effort: M. Privacy: none. Confidence: low.

### G. Bike, e-bike, Citi Bike

**G1. Citi Bike nearby: bikes and docks, e-bike counts (live)**
- Gain: "Citi Bike dock with 7 e-bikes 140 m from the station exit; 3 empty docks at the destination". People check this at the subway exit.
- Hooks: `LiveFeeds` new `citiBike()`; static `station_information` stored in a pack (801 KB, updates slowly) and `station_status` fetched live (1.08 MB, ttl 60 s); `TransitContext` note; Walk screen destination card; deep link via `rental_uris` (opens the Citi Bike app to unlock; free handoff, nothing to build).
- Data: GBFS 2.3 (F6). Keyless. Whole-system file, so no location leak. Footprint: ~1 MB per refresh is heavy on cellular: fetch only on user tap, with gzip, and cache 60 s.
- Effort: M. Privacy: none. Confidence: high (LIVE); **read Lyft's data terms before shipping** (UNVERIFIED).
- Coverage: Citi Bike covers much of Manhattan, Brooklyn, Queens (west/mid), Bronx (south), Jersey City, Hoboken; not all five boroughs. Say so.

**G2. Bike-lane and greenway routing for e-bike/bike users**
- Gain: protected lanes over unprotected; Harlem River Greenway, Hudson River Greenway, Old Putnam, Mosholu, Pelham Bay greenways. The big map apps route bikes through lanes inconsistently; a local preference toggle is a daily win.
- Hooks: second `PedestrianProfile`-style `BikeProfile` on the *drive* graph (`nyc_roads.cwg`, rw types 1,2,3,4,9 drivable) plus path segments from the walking graph; bike facility fields from `mzxg-pwib` keyed to LION `segmentid`, so join is cheap (key already shared with the graph).
- Data: `mzxg-pwib` (LIVE). Facility class (protected, standard, shared, greenway) fields exist. Bike lanes change fast; version the pack monthly.
- Effort: L (new graph mode, bike cost model, safe-street rules). Privacy: none. Confidence: medium-high.
- Honest scope: this is not what CurbWatch is *for*; do after A-D unless the owner wants bike users.

**G3. e-bike rules and parking/charging hints**
- NYC e-bike speed limit and sidewalk rules (class limits, 15 mph for e-bikes, no sidewalk riding): verify current local rules from nyc.gov before encoding (UNVERIFIED here). A short "rules card" shown on first e-bike use is low-risk, high-value.
- Effort: S. Confidence: medium. No data feed needed.

**G4. Bike parking near the destination**
- NYC DOT bike rack / bike corral data exists as an open dataset (UNVERIFIED ID). Effort: S-M. Confidence: medium.

### H. Night and safety (be careful)

**H1. Honest position.** Do **not** build a "crime-avoiding route" using NYPD complaint data.
- Why: (a) complaint data records *reports and policing*, not risk: heavy-patrol blocks look "worse"; (b) small counts per segment are noise; (c) it stigmatises the Bronx neighbourhoods this app's owner cares about; (d) liability when a "safe" route is not; (e) any per-segment score invites discriminatory proxy use. I verified nothing about it and recommend against it.

**H2. Privacy-safe, physical-environment night route preferences (what to build instead)**
- Prefer: continuous commercial frontage (PLUTO ground-floor land use, in the datasets), well-trafficked streets (near subway entrances, 24 h bus routes), avoid dark stretches *by physical type*: long park/cemetery edges, underpasses/under-el sections without frontage, construction fencing. Show *why* in words ("this stretch is a 400 m park edge with no storefronts").
- Hooks: `TurnCosts`/`timeFactor` already supports per-edge multipliers, and the walk router already takes `when`.
- Data: PLUTO `64uk-42ks` (secured), parks footprints, DOB sheds. **Street lights are not available** (Masterfile 31); do not imply lighting data.
- Effort: M. Privacy: none (on-device). Confidence: medium. Label as a *preference*, not "safe".

**H3. Share my walk with a trusted contact (no server)**
- Gain: a one-tap share-sheet message with a link to the destination and ETA, using the OS share sheet only. No backend, no account, no continuous tracking.
- Hooks: Masterfile 26.1 item 15 already lists it. Effort: S-M. Privacy: low (user-initiated, goes to the user's chosen app). Confidence: high.

**H4. "I'm back at the car" check-out**
- Gain: auto-clears the walk-back session; optional "ping me if I haven't arrived in X min" local notification only (no one else is told).
- Effort: S. Privacy: none. Confidence: high.

### I. Ferries, bridges, other modes

**I1. Ferry hop in the walking graph**
- Gain: the graph has six components. A Staten Island Ferry or NYC Ferry hop (St. George - Whitehall; Wall St - Bay Ridge etc.) is the only link between some of them. Park at St. George, ferry to Manhattan, walk to the office. The SI Ferry is free and runs 24 h (UNVERIFIED hours; read the GTFS calendar).
- Hooks: add ferry terminals as nodes with *scheduled edges* in a separate "transit overlay" (the `.cwg` is a static pedestrian graph; the ferry edge needs time-of-day). Walk router stops at the pier; "ferry leg" is a card, not a graph path.
- Data: Staten Island Ferry GTFS (NYC DOT, free, DOC); NYC Ferry GTFS/GTFS-RT (F10: **licence is vague, revocable, personal-use wording; get written permission before bundling or showing live data**).
- Effort: M for static, L for live. Privacy: none. Confidence: medium (static), low-medium (NYC Ferry live).
- Note: Rockaway, Soundview (Bronx), Astoria, Governors Island routes matter to Bronx users: Soundview is the only Bronx NYC Ferry stop I know of; verify.

**I2. Pedestrian bridges: a verified "can I walk this?" list**
- Gain: "Walk to Randalls Island/Queens via the Triborough ped path" or "to Manhattan via Willis/Third/Macombs Dam" and a warning when a route tries a bridge with no walkway (Whitestone, Throgs Neck, Verrazzano except the Marathon).
- Data: LION rw 3 with `NV`; the name list in `build_road_graph.py` is a *heuristic*, so build an owner-verified allowlist of 25-30 bridge/path crossings with a source link each and a golden-route test. Hours (some ped paths close at night or in bad weather) are UNVERIFIED.
- Effort: S for the test, M for the allowlist. Privacy: none. Confidence: medium.

**I3. PATH and NJ Transit**
- PATH has a static GTFS; official real time was not found, and I propose only static schedule and station accessibility. Skip NJ Transit (outside the borough scope).
- Effort: M. Confidence: low.

**I4. Bus: stops, routes and SBS (static only)**
- Gain: "Bx12 SBS stop 60 m away, camera-enforced bus lane on this block". The static bus stop data is already in the pack; real-time bus requires a key (F5: do not build it).
- Hooks: already in `TransitContext` (stop/lane/camera notes). Effort: S to extend citywide (ETL). Confidence: high (static).

### J. Language and low-vision

**J1. Multilingual transit and walk phrases**
- Gain: Spanish, Chinese (Simplified/Traditional), Russian, Bengali, Haitian Creole, Korean, Arabic, Urdu, Yiddish, French, Polish and Italian are all present in `curb_locales.dart`. Transit instructions ("take the entrance on the corner", "elevator out of service") need to be added to `NavText`/`nav_strings.dart` in each; currently the transit notes in `TransitContext` are English strings.
- Hooks: `NavText` marker pattern (ramp markers are already language-neutral); transit notes should emit *keys + parameters*, not English text, so TTS can speak them in any language (`ttsTags` exist per locale).
- Data: none. Effort: M (string work per language is the cost, and needs native review; the locale file already tracks `badge` for checked dictionaries).
- Privacy: none. Confidence: high. Honest limit: machine-translated safety text is risky; keep each phrase short and reviewed.

**J2. Screen-reader and low-vision walking**
- Gain: turn-by-turn that a blind user can follow: "Walk 120 m north on Webster Ave, then turn left on E 169 St. APS crossing at this corner." Haptic cues, large high-contrast arrow, step announcements.
- Hooks: nav screen has `liveRegion`; Walk screen needs `SemanticsService.announce` on step change, a text-first mode (no map needed) and a way to read "distance to the car" without sight. Masterfile 26.2 flags this as partial.
- Data: APS (E4) adds real value for blind users. A compass sensor is not integrated (course over ground only, Masterfile 26.2), so heading lags until the user walks a few steps. That matters most for low-vision users: add `flutter_compass`-style sensor after a device test.
- Effort: M. Privacy: none. Confidence: high that it is worth doing; **device testing with TalkBack and VoiceOver is the missing evidence**.
- Honest caveat: a centerline graph cannot guarantee a blind-safe path; say "guidance, not a substitute for a cane or guide dog".

**J3. Simple English everywhere**
- `en-XS` already exists; make sure transit and walk strings exist at that level (plain-language alerts are the best accessibility win for many riders).
- Effort: S. Confidence: high.

### K. "Guide me to the car" improvements (last mile)

**K1. Start from the subway exit, not from "where you are"**
- Gain: you emerge at an unfamiliar exit; the app asks "Which entrance?" or auto-picks the nearest entrance and routes from it, since underground GPS is unreliable. Reduces wrong-turn starts.
- Hooks: entrances in pack, Walk screen "start" selector, `dead_reckoning.dart`.
- Effort: S-M. Privacy: none. Confidence: medium-high.

**K2. Return-leg preparation while still on the train**
- Gain: "Next stop is yours. Car is 7 min from the exit; ASP starts at 8:30; two police tow trucks..." (never plate data, no tow data). Notification before arrival uses GTFS-RT predicted arrival (A3) or a user-set stop.
- Effort: M. Privacy: none (all on-device). Confidence: medium. Needs background location; the Masterfile says that waits for Play justification.

**K3. Compass arrow polish** (Masterfile 26.2: course over ground only)
- Add the phone compass sensor; flag magnetic interference near steel (elevated tracks). Device test needed. Effort: S-M. Confidence: medium.

**K4. Garage/lot level memory** already partially built (garage level from photo, 26.2). Extend to "garage name + level + entrance on street". Effort: S. Confidence: high.

**K5. Alternative end points: "closest legal curb to where you are going"** — already R5 (destination search) in the backlog. Extend with transit: "closest curb to the station *entrance* that is legal for 10 h". See B2.

### L. Other small, high-yield items

- **L1. Station-closure and "skip-stop" overlays on the map** using alert geometry: S on top of A1.
- **L2. "Late-night and weekend service" icon** per station (frequency summary from GTFS): M.
- **L3. Bus stop "no standing" note** exists; add "bus lane hours" field verification (Masterfile 27.6 lists hours as unverified): S.
- **L4. School and hospital zone notes near stations** (needs sign data join): M.
- **L5. Stadium day** (Yankee Stadium; Etihad Park, Queens later) park-and-ride-by-subway tip: Masterfile 27.3 item 10 covers the schedule; the *transit alternative* ("take the 4/B/D, 8 min walk") is S on top of B2.

---------------------------------------------------------------------------------------------------

## 5. Data and architecture notes that will bite

1. **Transit pack is Bronx-only.** Run `build_transit_pack.py` with citywide scope (subway 5.6 MB GTFS is fine; the bus GTFS is per borough and quarterly, so cutovers need handling) before any citywide transit idea. Pack-size estimate: unverified; the Bronx pack is 1.04 MB, so citywide could be 5-10 MB (guess).
2. **IDs differ across sources.** `complex_id` (5f5g-n3cz/39hk-dx4f), GTFS `stop_id` (R01 style), elevator `elevatormrn`/`equipmentno`, `station_mrn` in amenities. The Masterfile already says "reconcile once in the ETL"; A1/A2/A3 all depend on it. Add `gtfs_stop_id` and `mrn` columns to the pack.
3. **Protobuf and realtime parsing** is a new dependency (`gtfs-realtime-bindings`) and payload size per poll (130-900 KB). Prefer JSON feeds where they exist (alerts, elevators, GBFS): these are exactly the ones that are cheap and safe to start with.
4. **Keyless is observed, not promised** (F1, F5). Design every live feature to fail to a static note, show the feed timestamp, and have a kill switch (the pack/config update path).
5. **MTA licence.** Free data, but bullets/logos/maps need a licence (F13), and Masterfile 27.5 asks the owner to email opendata@mtahq.org about bundling simplified shapes. Keep that email on the list; it gates anything that stores more than station points.
6. **NYC Ferry licence** (F10) is the vaguest; static SI Ferry data is safer. Ask before using NYC Ferry live data.
7. **Curb-ramp data is old** (Oct 2021 `rowsUpdatedAt`, F8) and explicitly not an ADA compliance statement.
8. **Walk graph needs a sidewalk/crossing layer** to be a real accessibility tool; the cheapest honest step is node-level ramp info plus a hard "no steps" filter once E2 is done.
9. **Device testing**: the Masterfile's own rule: nothing in nav is device-tested. Anything labelled accessibility or night needs real-world test routes (Bronx field protocol: Fordham Rd, Grand Concourse, Arthur Ave, Co-op City).

---------------------------------------------------------------------------------------------------

## 6. Gaps I could not close (honest list)

- Current subway base fare and Metro-North/LIRR fare tables: not verified; no machine-readable fare feed.
- Whether any Bronx station beyond Woodlawn has a public lot; SIR and Queens LIRR lot lists: unverified.
- Whether ENE `equipmentno` maps one-to-one to amenities `amenity_id` (entrance-level elevator geometry).
- Whether `ufzp-rrqu` `cornerid` joins to the app's LION nodes, and what `e7gc-ub6z` actually contains.
- PATH real time, Roosevelt Island Tram, Governors Island ferry data: not checked.
- NYPD or lighting-based night data: deliberately not pursued (H1).
- Citi Bike data licence text; NYC Ferry key requirement; MTA GTFS-RT terms page (not read).
- NYC sidewalk-width dataset: none confirmed (derive from `52n9-sdep`).
- Cooling-centre, drinking-fountain, bike-rack dataset IDs: not captured.
- All timings, battery costs and pack sizes for citywide transit: guesses until measured on a device.

---------------------------------------------------------------------------------------------------

## 7. Ranked top 15 (value for effort, honesty-adjusted)

1. **B2 "Where to park near this station" (commuter-legal curb search, safe-until time)**: the one thing nobody else does, data and engine already exist. M.
2. **A2 Elevator/escalator outage on the walk-to-station line**: LIVE keyless feed, directly serves accessibility, fixes the risk of showing a static "step-free" label. M.
3. **A1 Live service alerts on nearest station and line (plus weekend banner A6)**: LIVE JSON keyless, whole-file fetch, no location leak, huge weekend value. M.
4. **C1 Entrance-level routing (nearest/step-free/entry-allowed entrance)**: data is already in the pack; saves real minutes at big Bronx complexes. S-M.
5. **D2 + D4 Chained leave-by (walk + station + train) with ASP alarm**: ties the app's strongest feature (ASP alarms) to transit. M.
6. **B1 Park-and-ride planner vs congestion toll**: toll code exists; needs run-time table and honest fare handling. L, but the headline feature.
7. **G1 Citi Bike bikes/docks/e-bikes at the exit**: LIVE keyless GBFS; read the terms first. M.
8. **I2 Verified pedestrian-bridge allowlist and golden-route tests**: cheap, protects trust (a wrong "walk across Throgs Neck" is a safety bug). S-M. Do before release.
9. **D1 Pedestrian profiles (stroller, wheelchair, older adult, crutches) with honest ranges**: cheap, uses the existing profile pattern. S-M.
10. **J2 Screen-reader and low-vision walk mode + APS crossings (E4)**: strong values fit; needs device test with TalkBack/VoiceOver. M.
11. **J1 Multilingual transit/walk strings** (emit keys, not English text) for the 15 locales already shipped. M.
12. **B3 Walking isochrone around stations (5/10/15 min on the real graph)**: replaces the straight-line radius. M.
13. **A3 Next trains at the nearest station** (GTFS-RT parse): high delight, needs protobuf and a stop-id reconcile first. L.
14. **E1/E2 Step-free routing: node-level ramps + split step streets from paths**: highest social value, but the data is old and the graph is centerline-only, so ship only with honest wording ("ramp recorded"). L.
15. **H2 Physical-environment night preferences + H3 share-my-walk (no crime scores)**: a privacy-safe answer to the night-safety request. M.

Just outside the top 15: F1/F2 shade and covered-walk routing (L, medium confidence), I1 ferry hop (M static, vague NYC Ferry licence), G2 bike/greenway routing (L, off the app's core), B4 last-train return check (M-L), A5 crowd-confirmed outages (needs a server; skip for now).

Suggested first sprint (nothing here needs a new server or paid service): fix the Masterfile (F3 keyless elevators), run the bridge/golden-route test (I2), extend the pack ETL citywide with `gtfs_stop_id` and `mrn`, then A2 + A1 + C1 + B2 in that order.
