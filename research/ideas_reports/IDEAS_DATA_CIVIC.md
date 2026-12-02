# Bronx CurbWatch: new NYC data and civic-tech features (read-only audit)

Auditor role: NYC open-data / civic-tech. Date of live checks: 2026-12-02 (UTC). No repo file was edited.
Method: read `docs/MASTERFILE.md` (sections 3, 16, 22, 27, 32-35), `tools/data/MANIFEST.json`, `backend/etl/ingest_and_parse.py`, `backend/api/main.py`, `mobile/lib/core/nav/live_feeds.dart`, `nyc_open_data.dart`, `rule_evaluator.dart`. Every dataset below was hit live (Socrata `/api/views/<id>.json` for name, columns and `rowsUpdatedAt`; `/resource/<id>.json?$select=count(*)` for rows) unless marked UNVERIFIED. "Verified" below means I ran the call in this session.

Rules applied: free and keyless only; no paid service or paid key; live feeds 2025-2026 only; `nc67-uf89` and `qmh3-uvgq` never touched; anything leaving the phone is an anonymous k>=5 aggregate with no plate, registration, vehicle or summons field. Effort S/M/L = days / about a week / more. Privacy risk is low unless stated. Confidence is in the data and plug-in claim, not in demand.

---------------------------------------------------------------------------------------------------

## 0. Read this first: three findings about what the app already does

### 0.1 The permit "hard no stopping" finding is wrong at scale, and the ETL cannot classify by type
Verified facts (Bronx, `tqtj-sjs8` "Street Construction Permits (2022 - Present)", updated 2026-12-01):
- Permits active on 2026-12-02 (`issuedworkstartdate <= today <= issuedworkenddate`, `upper(boroughname)='BRONX'`): **12,492**.
- Only **2,229** of them are one of five roadway-or-curb-occupying types (OCCUPANCY OF ROADWAY AS STIPULATED 751, PLACE MATERIAL ON STREET 557, D.D.C. CONTRACTOR MAJOR RECONSTRUCTION 444, PLACE OPEN CONSTRUCTION DEBRIS CONTAINER ON STREET 286, PLACE CONSTRUCTION OFFICE TRAILER ON STREET 191). The rest are mostly sidewalk-only or paperwork-only types: PLACE EQUIPMENT OTHER THAN CRANE OR SHOV 3,512 (equipment type is blank on 8,980 of the 12,492 rows), OCCUPANCY OF SIDEWALK 684, TEMP. CONST. SIGNS/MARKINGS 403, TREE PITS 368 (+270 protected), CROSSING SIDEWALK 364, INSTALL TRAFFIC SIGNALS 360, PED RAMP 316, TEMPORARY PEDESTRIAN WALK 246, REPAIR SIDEWALK 157.
- By type alone, at least 8 of 10 active Bronx permits do not take a curb lane. The engine (`rule_evaluator.dart` lines 515-530) emits `FindingSeverity.hard` / `noStopping` for every permit whose window includes now, with no type and no hours.
- ETL bug (verified by reading code against live columns): `ingest_and_parse.py` line ~986 reads `purpose` with `pick(r, "purpose", "permittypedescription", "permit_type")`. Live columns are `permittypedesc` and `permitpurposecomments`. None of the three guessed names exist, so `purpose` is always None, and the UI always shows the generic "street work" text. The type is never stored, so the engine cannot be correct even if it wanted to.
- Over-broad join (verified by reading line ~829): `for sid in (narrowed or cands)` - when from/to streets do not narrow, the permit attaches to EVERY segment on that street name. A permit on one block of a Bronx avenue becomes a "no stopping now" on the whole avenue.
- Window trap: permits carry only dates (`issuedworkstartdate`/`issuedworkenddate`), not work hours; many span months. A date window is not a 24-hour closure.

Correct approach (proposed, S-M effort, no new data source):
1. Store `permittypedesc`, `equipmenttypedesc`, `permitlinearfeet`, `specificstipulations`, `pavementshortdesc`/`sidewalkshortdesc`, `oftcode` in `construction_permits` (schema v4).
2. Classify by type into three classes: **CURB (soft, "possible curb loss, verify the sign")**: OCCUPANCY OF ROADWAY, PLACE MATERIAL ON STREET, debris container, office trailer, DDC/DEP/utility major reconstruction and installation types, REPAIR GAS, DOT IN-HOUSE PAVING, PLACE EQUIPMENT with a vehicle-class `equipmenttypedesc` (Excavator, Boom Truck, Jersey Barrier, crane). **SIDEWALK/ADMIN (no curb finding, optional info row, and useful for walk-back and ramp warnings)**: sidewalk types, tree pits, ped ramp, crossing sidewalk, embargo waiver, temporary pedestrian walk, traffic signal install. **UNKNOWN**: soft info only.
3. Hard only with a stronger source: a matching row in `i6b5-j7bu` street closures (block-level, `segmentid`) or a posted-sign hit, never from a permit type alone. Scale softness by `permitlinearfeet` versus block length (a 30 ft dumpster is not a block closure).
4. Join by LION `segmentid` or `oftcode` (on/from/to) instead of street name; if from/to do not narrow the match, drop the permit rather than spread it.
5. Show "work hours unknown" unless `specificstipulations` states them; cap the soft finding to daytime by default and flag as an assumption.
Confidence: high on the diagnosis (live counts, code read), medium on the exact class table (needs one pass over the 40 most common types and a sign sample).

### 0.2 `tvpp-9vvx` events and `tg4x-b46p` film permits are in the lake but not in the app; film is not a live feed
- Events `tvpp-9vvx`: live, 5,696 rows, updated 2026-12-01; 432 rows start on or after 2026-12-01. Bronx rows on 12-01 include "Full Street Closure" 6, "Sidewalk and Curb Lane Closure" 17, "Pedestrian Plaza" 35, "N/A" 372.
- Film permits `tg4x-b46p`: **latest `startdatetime` is 2026-09-02; zero rows start after 2026-09-02** although the dataset metadata says updated 2026-12-01. Do not promise a "film shoot today" finding; treat as stale until rows after today appear (add a freshness gate: max start >= today minus 7 days, else hide the layer). Masterfile 27.2 already notes that the events dataset carries film only when streets are affected 5+ days.

### 0.3 Already used or secured (do not re-propose)
Used in app/ETL: signs `nfid-uabd`, hydrants `5bgh-vtsn`, ParkNYC faces `e7yp-wx55`, permits `tqtj-sjs8` (see 0.1), LinkNYC `s4kf-3yrf`, garages `w7w3-xahh` (Issued Licenses; 235 active "Garage & Parking Lot" rows in the Bronx, verified), closures `i6b5-j7bu` (nav live feed), NWS `api.weather.gov` (nav weather by fixed borough point; backend alerts), ASP holiday .ics, snow-priority class (carried in the nav road graph from the centerline). Secured in the lake but unused by the app: crashes `h9gi-nx95`, events `tvpp-9vvx`, 311 `erm2-nwe9` (only used for the status tracker), DOB `rbx6-tga4`/`w9ak-ipjd`, resurfacing `ffaf-8mrv`, ramps status `e7gc-ub6z`, FloodNet metadata `kb2e-tjy3`, bus lanes `ycrg-ses3`, centerline `inkn-q76z`, speed humps `jknp-skuy`, bike routes `mzxg-pwib`, benches, bus stops, `parking_violation_agg` (k>=5 by block-month, used by ticket risk).

---------------------------------------------------------------------------------------------------

## 1. Street-cleaning, ASP, snow, DSNY

| Item | Dataset / URL (verified) | License / conditions | Plugs in | Feature for a New Yorker | Effort | Privacy | Conf |
|---|---|---|---|---|---|---|---|
| SweepNYC mechanical-broom visits | Socrata `c23c-uwsm`, 10,118,515 rows, 3 columns (`physical_id`, `date_visited`, `cscl_version`), window 2023-10-27 to 2026-10-31, one row per segment per day | NYC Open Data ToU; DSNY | New "swept" pack: join `physical_id` to centerline `inkn-q76z` `physicalid`; keep last visit per segment, Bronx only | "Broom passed here at 8:12 this morning" next to the ASP card; "swept this week" heat on map. Informational ONLY: the sweeper-myth lock stays, the rule applies whether or not the broom came | M | none (public, no user data) | Med-high |
| ASP holiday suspensions | .ics `https://www.nyc.gov/html/dot/downloads/misc/2026-alternate-side.ics` (200, 23 KB) and `2027-...`; already ingested (118 events) | NYC.gov, needs a normal User-Agent | Existing `sync_asp_calendar.py` | Already built. Gap: weather/emergency suspensions | - | none | High |
| Emergency/weather ASP suspensions | No machine-readable feed found. DOT publishes one HTML press release per suspension (pattern `.../pr2026/suspension-of-alternate-side-parking-regulations-jan-31-26.shtml`, returns 200); 311 portal article `KA-01011`; `@NYCASP`; Notify NYC RSS redirects (302, no usable feed verified). The 311 public API needs an api-portal key: excluded | NYC.gov pages | Backend scraper of DOT press-release index into the signed overrides doc; app shows "ASP suspended today" banner | Banner on the ASP card and a "moved car? you may stay" prompt; reduces needless 6 am moves | M | none | Med (scrape is fragile; index page URL not verified) |
| DSNY sanitation sections/frequencies | `rv63-53db` DSNY Frequencies (610 polygon rows, updated 2026-09-22), `ak2e-nbe8` Zones, `i6mn-amj2` Districts | NYC Open Data | New small pack: point-in-polygon to section | "Trash and recycling days at this address block" and a warning that a parked car on pickup morning can block trucks (no legal rule implied) | S | none | High |
| Snow priority designation | `sh4i-rsb8`, 110,889 rows, last updated 2024-02-06; the `borough` column holds DSNY district numbers (values 1, 2, 5, 8, 9, 10, 11), not borough codes; classes C/S/H/V | NYC Open Data | Already in nav graph | Already used for routing. Not a live status. Stale for a "2025+" rule: show as base geometry with age | - | none | High |
| PlowNYC status | `rmhc-afj9`, 475,113,323 rows (`physical_id`, `last_visited`, `snapshot`), latest `last_visited` 2026-02-25 | NYC Open Data | Event-only layer, query a time window | "Plowed 40 min ago" on a street during a snow event. Only populated during snow; never query without a time filter | M | none | Med |
| Salt usage `tavr-zknk`, DSNY special waste sites `242c-ru4i` (updated 2026-12-02) | catalog-verified | NYC Open Data | skip salt; waste sites low | low value | S | none | Med |

Trap: SweepNYC has no rows after 2026-10-31 (0 rows since 2026-11-15, verified). This is probably seasonal but UNVERIFIED; gate the "swept" label on `max(date_visited) >= today - 3` and say "season data ends 2026-10-31" otherwise. Do not show it as proof of safety.

---------------------------------------------------------------------------------------------------

## 2. 311 (aggregate only)

`erm2-nwe9` (1,567,134 rows in the lake, updated 2026-12-02). Counts since 2026-01-01 citywide (verified), by complaint type: Illegal Parking 585,781; Blocked Driveway 181,101; Street Condition 119,617; Abandoned Vehicle 68,986; Snow or Ice 55,235; Traffic Signal Condition 54,961; Street Light Condition 38,058; Derelict Vehicles 33,149; Sidewalk Condition 25,089; Street Sweeping Complaint 8,281; Curb Condition 8,263; Street Sign - Damaged/Dangling/Missing 5,125 / 3,812 / 3,352; Broken Parking Meter 2,714. Illegal Parking descriptors: Blocked Hydrant 161,982; Posted Parking Sign Violation 144,710; Blocked Sidewalk 85,584; Commercial Overnight Parking 39,810; Blocked Crosswalk 37,196; Double Parked Blocking Traffic 31,930; Blocked Bike Lane 18,683. Hydrant-outage side: complaint_type `Water System` descriptors "Fire Hydrant Emergency (FHE)", "Hydrant Running (WC3)", "Hydrant Defective (WC2)" (DEP).

| Feature | How | Who it helps | Effort | Privacy | Conf |
|---|---|---|---|---|---|
| Blockface "friction score" | Count Illegal Parking by descriptor per block face per month, publish only cells with n>=5 (same rule as `parking_violation_agg`), last 12 months. Shows "this block draws many blocked-hydrant/driveway calls" | A driver choosing where to park; a resident reporting | M | Low: public data, no personal columns (use `unique_key`, dates, descriptor, lat/lng rounded to block) | High |
| Broken-meter and missing/damaged-sign hot spots | `Broken Parking Meter` and `Street Sign - Missing/Damaged` points joined to meters `693u-uax6` and signs `nfid-uabd`; "a sign on this block was reported missing 3 weeks ago, verify before you pay a ticket" feeds the `verify_on_sign` notice (limitation L39) | Anyone parking next to a damaged sign; supports dispute evidence | S-M | none | Med-high |
| Open-case awareness | Show "311 case open for blocked hydrant here" from `status` (closed vs open) so the user does not duplicate reports | Reporter | S | none | Med |
| Snow or Ice and Street Condition heat | Aggregate to segments; show during snow events | Walkers, drivers | S | none | Med |

Traps: hydrant blocking is under Illegal Parking > descriptor, while hydrant OUTAGES are Water System/Water Maintenance with two naming generations ("Hydrant Running (WC3)" vs "Fire Hydrant Running"); descriptors change over time, so group by a maintained mapping table. 311 location is a complainant-chosen address, not a verified violation: label as "reports", never "violations". Never ingest personal fields (names, phone, `incident_address` at house number level).

---------------------------------------------------------------------------------------------------

## 3. Closures, advisories, permits, events

| Item | Dataset / URL (verified) | License | Plugs in | Feature | Effort | Priv | Conf |
|---|---|---|---|---|---|---|---|
| Street closures by block | `i6b5-j7bu`, 2,808 rows, updated 2026-11-30; Bronx code `X`, 276 rows since 2025 | NYC ToU | Existing nav feed (citywide). New: use in the PARK verdict as the only HARD permit-class source | "Full closure on this block until Friday" as a hard finding on the curb card | S | none | High |
| Permitted events | `tvpp-9vvx`, see 0.2; columns `event_name, start_date_time, end_date_time, event_type, event_borough, event_location (free text), event_street_side, street_closure_type, community_board, police_precinct` | NYC ToU | New "events" pack (ETL) | Parades, street fairs, farmers markets, block parties as dated soft/hard overlays. `street_closure_type` drives severity: Full Street Closure = hard in window; Sidewalk and Curb Lane Closure = hard on curb side; Pedestrian Plaza and N/A = info | M | none | High |
| Street construction permits (correct use) | `tqtj-sjs8`, section 0.1 | NYC ToU | permit pack v4 | Honest "work on this block" instead of blanket no-stopping | S-M | none | High |
| Weekly traffic advisory | HTML only: `https://www.nyc.gov/html/dot/html/motorist/weektraf.shtml` (200, 35 KB). Not a data feed (the DOT data-feeds page lists it only as a link) | NYC.gov | Do not scrape for verdicts | Skip as a rule source. Bridge/tunnel closure copy could feed an info card, but the page I fetched still carried a 2026-11-01 item, so it lags | - | none | Low |
| Resurfacing | `ffaf-8mrv`, 2,429 rows, updated 2026-12-01 (Bronx code `X`) | NYC ToU | Existing lake | "Street is being repaved this week, move car" ahead of the no-parking signs; DOT posts temporary signs 24+ hours before, so tag as "signs expected", not a legal fact | S | none | Med |
| DOB sidewalk sheds / permits | `w9ak-ipjd` (2,103 rows, updated 2026-12-01), `rbx6-tga4` | NYC ToU | Existing lake | Walk-back warning: "sidewalk shed on route"; no parking finding | S | none | Med |
| Open Streets | `uiay-nctu`, 391 rows; latest `apprenddat` 2025-07-31, latest start 2024-12-08 | NYC ToU | do not use | Stale (not a 2026 feed). Re-check next season | - | - | High (that it is stale) |
| Pedestrian plazas | `k5k6-6jex`, 93 polygons, updated 2026-12-02 | NYC ToU | Overlay | "Plaza: no vehicles"; avoids false "legal parking" next to a plaza | S | none | High |
| Protected streets / capital reconstruction | `wyih-3nzf` (24,365 rows, updated 2026-11-30); `jvk9-k4re` returned 0 rows | NYC ToU | Info on moratorium | "Newly paved: no street cuts for N years", minor | S | none | Med |

Trap: events and film locations are free text (`event_location`, `parkingheld`) listing "X STREET between A and B" strings; geocode with LION by (street, from, to), never by fuzzy match to one name. Dates are NYC wall clock with no zone; use the existing `NycClock`.

---------------------------------------------------------------------------------------------------

## 4. Crashes, Vision Zero, speed, signals, safety

| Item | Dataset / URL (verified) | License | Plugs in | Feature | Effort | Priv | Conf |
|---|---|---|---|---|---|---|---|
| Crash hot spots | `h9gi-nx95`, 24,884 Bronx rows since 2025-01-01 (to 2026-11-29); coordinates on 24,634; `on_street_name` on only 16,207; **9,495 crashes since 2025 have a NULL borough** | NYC ToU | New crash pack at segment level, k>=5 per segment per year | "Crash-prone block: 12 crashes in 2025-26" chip; "park on the safer side" nudges; weight for the walk-back route | M | Low if you drop all person/vehicle detail | High |
| Crash persons / vehicles | `f55k-p6yu`, `bm4k-52h4` | - | AVOID | Vehicles table carries registration-state, make and year fields; persons carries age/sex. Out of scope under the "no vehicle/summons fields" rule. Use only the crashes table | - | High | High |
| VZV speed limits | `5mad-ntua`, 141,444 rows; `postvz_sl` values 0..50 (25 mph = 115,394; 20 mph = 4,990 segments, usually school/slow zones) | NYC ToU | Nav speed-limit sign (Masterfile 35 says built) and a school-zone proxy | "20 mph zone" tag; slow zones `bqye-aqft` (28), arterial slow zones `2i8t-es4u` | S | none | High |
| Speed cameras / red-light cameras | **No open location dataset exists.** Catalog searches for "speed camera", "red light camera" and "school zone" return nothing; the DOT data-feeds page lists only a quarterly unreadable-plate XLSX. The camera violation table is `nc67-uf89`: banned | - | Proxy only: 20 mph segments + schools from Facilities `ji82-xba5` (updated 2026-07-16) | Show "school zone, speed enforcement likely" without claiming camera positions or hours (hours UNVERIFIED) | S | none | High (absence); Med (proxy) |
| Signal timing / retiming | `d8dp-wfee` signal retiming (444), `xc4v-ntf4` leading pedestrian intervals (6,817), `de3m-c5p4` accessible ped signals (4,556), `8kuj-2n3u` Barnes Dance, `9tj3-ecrv` queue-jump, `ps5m-zmfg` TSP | NYC ToU | Overlay only | No phase-level timing exists as open data. Use for walk routing: "LPI signal: cross with a head start" | S | none | High |
| Speed humps | `jknp-skuy` 965 rows (secured) + SRTS `9n6h-pt9g` (61,547 request/status rows, updated 2026-12-02) | NYC ToU | Existing | SRTS adds "speed hump requested/planned": low | S | none | Med |
| Traffic volume counts | `7ym2-wayt`, 1,875,154 rows; Bronx 308,124; years through 2026; updated 2026-03-20; columns `segmentid, yr, m, d, hh, mm, vol, direction` | NYC ToU | Nav time-of-day multipliers by segment (replaces borough-hour guess in `conditions.dart`) | Better "typical Tuesday 5 pm" ETAs; show "busy side" | M | none | Med-high |
| Real-time traffic speeds | `i4gi-tjb9`, 114M rows, newest `data_as_of` 2026-12-02 07:33; also keyless text feed `https://linkdata.nyctmc.org/data/LinkSpeedQuery.txt` (200, 69 KB) | NYC ToU / DOT disclaimer | `live_feeds.dart` (citywide pull, no position) | Live slowdown on arterials and highways in the route cost | M | none | Med |

Trap for speeds: of the 875 links reported in the last window, **283 have status -101 (no reading, speed 0)**; filter `status = 0`. `speed` and `travel_time` are text columns in Socrata (SoQL `avg()` fails); cast in the client. Links are mostly arterials and highways, not local streets. The two feeds use different timestamp formats ("12/2/2026 10:53:03" vs ISO) and different time conventions: normalize. Use only 2025-2026 rows: always filter by `data_as_of`.
Trap for crashes: always a bbox plus `borough IS NULL` OR `borough='BRONX'`; filtering on `borough` alone drops 9,495 rows; street-name keys have trailing spaces and abbreviations; one crash is one row with many vehicles (counts are per crash).

---------------------------------------------------------------------------------------------------

## 5. Trucks, bridges, parking supply, meters, EV, fuel

| Item | Dataset / URL (verified) | License | Plugs in | Feature | Effort | Priv | Conf |
|---|---|---|---|---|---|---|---|
| Truck routes | `jjja-shxy`, 32,939 rows (Through 13,305; Local 19,411; Limited Local 223), updated 2026-03-02; columns include `segmentid`, `routetype`, `restrictio`, `localbrg`, `thrubrg`, `localtunl` | NYC ToU | Nav router for truck/van profile and the existing overnight commercial rule | "Truck route" chip, "off-route: weight limit may apply", commercial vehicles routed on Through/Local routes | M | none | High |
| Bridge strikes (low-clearance proxy) | `jdn9-td9w`, 943 rows, updated 2026-12-02, 57 rows since 2025 (latest 2025-12-29); fields `main_street, cross_street, struck_overpass, truck_route, bin, lat/lng` | NYC ToU | Warning layer for tall vehicles | "Overpass struck 6 times here: low clearance" for box trucks, U-Haul, RVs. There is NO city clearance-height dataset (catalog search "low clearance" returned only this); do not print a height | S | none | Med-high |
| Bridge ratings | `4yue-vjfc`, 3,204 rows | NYC ToU | skip | Not useful for drivers | - | - | - |
| Licensed garages and lots | `w7w3-xahh` (used); 235 active Bronx rows; `detail` may carry capacity (UNVERIFIED) | NYC ToU | Existing `garages` | Garage fallback list; ADD `license_status` and expiry so closed garages disappear | S | none | High |
| Meter rates | `e7yp-wx55` (11,185 faces citywide; `meter_rate` Bronx values: Zone 3 = 845, Zone 2 = 380, Overnight Truck = 1, Off-Street = 3), rate zones `f72k-2u3b` (updated 2026-12-01; the `s7zi-dgdx` and `da76-p95d` ids are map views with no columns) | NYC ToU | Existing meter math | Zone name only; dollar rates are not in the faces table. Join zone to a hand-checked rate card from the ParkNYC rate page; label "check the meter" | S | none | Med |
| Meter locations/status | `693u-uax6`, 15,598 rows, updated 2026-11-30 | NYC ToU | Existing | "Broken meter" with 311 (section 2) | S | none | High |
| EV chargers | NYS mirror of the AFDC station list: `https://data.ny.gov/resource/bpkx-gmh7.json` (updated 2026-12-01, ungated; 670 rows with an EV network in the five boroughs; 39 stations of all fuel types in city = 'Bronx'; fields `ev_connector_types`, `ev_pricing`, `ev_level2_evse_num`, `ev_dc_fast_count`, `access_code`, `date_last_confirmed`) | Open NY terms; AFDC data is federal | New "EV pack" in ETL | "Free or paid charger near your destination" (example Bronx row: Free, J1772). The AFDC direct API needs an api.data.gov key: NOT used; this mirror needs none | S | none | High |
| Municipal EV usage | `kj7g-u4gp` (258,755 sessions, municipal lots; session data), `fc53-9hrv` fleet network | NYC ToU | skip | Fleet/municipal, not public availability, and per-session `driver_id`/`id_tag` fields = avoid | - | High | High |
| Gas stations | No free city dataset. `wn3j-2ia4` (NYS DAM, retail outlets with generators, updated 2026-08-06) is a niche subset. OpenStreetMap via Overpass would work but is ODbL share-alike (the project's own open decision, Masterfile 35) | ODbL | Hold until the licence decision | "Gas near me" | M | none | Med |
| Carshare curbside / garages | `wkij-g2bh` (257 curbside spots, updated 2026-08-12), `j4y5-w7iq` | NYC ToU | Overlay | "Reserved carshare spot: do not park" | S | none | Med |
| E-scooter corrals / bike parking | `hjz2-y62k` (573, updated 2026-11-02), `592z-n7dk` (38,255 racks) | NYC ToU | Walk/ride layers | Avoid parking in corrals; rack locations | S | none | Med |
| Citi Bike status | `https://gbfs.citibikenyc.com/gbfs/en/station_status.json` (200, ~1 MB) and `station_information.json` (2,519 stations, last_updated 2026-12-02), keyless, but the City disclaims the data | Lyft/Citi Bike terms (read them before shipping) | Park-and-ride layer | "Dock a Citi Bike near the transit stop" | M | none | Med |
| Tow pound / towing | no open pound-location dataset; DOF Scofftow `qmh3-uvgq` is banned | - | Hand-curate the NYPD pound addresses (official page) | "Where is my car?" helper | S | none | Med |

Traps: ParkNYC faces use the side-of-street letter (N/S/E/W) while signs use "side" as left/right of an arrow; EV `access_code` can be `public` while the site is a private garage with a fee: show `ev_pricing` and `access_days_time` verbatim. AFDC `date_last_confirmed` can be years old: filter to 2025-2026 or display the age. Meter dataset rows (15,598) vs ParkNYC faces (11,185) do not share a key: match by street + side + from/to.

---------------------------------------------------------------------------------------------------

## 6. Curb, ramps, sidewalks, furniture, restrooms

| Item | Dataset / URL (verified) | License | Feature | Effort | Priv | Conf |
|---|---|---|---|---|---|---|
| Pedestrian ramps and status | `ufzp-rrqu` (2021), `e7gc-ub6z` (25,280 Bronx, updated 2026-12-01), complaints `jagj-gttd` | NYC ToU | Existing; make "do not block ramp" a visible finding; use ramp condition for the wheelchair walk-back | S | none | High |
| Sidewalk Management Database | `6kbp-uz6m` violations (315,406; updated 2026-12-02), `dntt-gqwq` inspections (406,706), `ugc8-s3f6` built (107,008). Contains owner/house fields | NYC ToU | Aggregate to block-level "sidewalk defect density" for step-free routing; drop `frstname` and house numbers | M | Medium: strip all name/lot fields before bundling | Med |
| Street pavement ratings | `6yyb-pb25`, 535,080 rows, updated 2026-12-01 (`systemrating`, `onstreetna`, `fromstreet`, `tostreetna`) | NYC ToU | "Rough road" for cyclists and low cars; nav comfort term | S-M | none | Med-high |
| Public restrooms | `i7jb-7jku`, 1,100 rows (Operational/Year Round 872, Seasonal 126, Not Operational 72), updated 2026-11-04; fields `hours_of_operation, accessibility, changing_stations, open` | NYC ToU | "Restroom near my car" after a long walk, with open hours and accessibility | S | none | High |
| Parks restroom inspections | `9byw-znpj` (736, winterized flag), `mp8v-wjtf`, `r8mb-budb` | NYC ToU | Winterization status avoids sending users to a closed park restroom | S | none | Med |
| Bus stops/shelters, benches, WalkNYC | in lake; WalkNYC `q49j-2bun` | NYC ToU | Walk-back rest points | S | none | Med |
| Street Seats | `d83i-6us7`: only 24 rows, last updated 2019 | NYC ToU | do not use (stale) | - | - | High |

---------------------------------------------------------------------------------------------------

## 7. Flood, heat, air, emergencies (the "park smart in weather" pack)

| Item | Dataset / URL (verified) | License | Plugs in | Feature | Effort | Priv | Conf |
|---|---|---|---|---|---|---|---|
| Stormwater flood maps | `9i7c-xyvv` NYC Stormwater Flood Maps: a blob (zip, 33.8 MB, updated 2024-07-03); scenarios Moderate (2.13 in/hr, 2050 SLR) and Extreme (3.66 in/hr, 2080 SLR). The second id I tried (`w8eg-8ha6`) returned 403 | NYC ToU | One-time ETL: rasterize/polygonize to a Bronx flood-prone flag per curb segment | "This block floods in a heavy storm: don't park here when a Flash Flood Warning is active" (the key feature) | M | none | High (data), Med (polygon clean-up) |
| FloodNet sensors and events | `kb2e-tjy3` 74 sensors (lowest_point_height_delta_inches, tidal flag), events `aq7i-eu5q`: 2,488 events since 2025-01-01, latest 2026-11-22 | NYC ToU | Existing metadata; add events as proof layer | "A sensor on this block recorded 14 in of water on 2026-09-xx". Citywide only 74 sensors, so use for confirmation, not coverage | S-M | none | High |
| NWS alerts | `https://api.weather.gov/alerts/active?point=lat,lon` (200; note a User-Agent is required). `?area=NY` returned zero alerts when I ran it; point queries need a fixed borough point (as `live_feeds.dart` does) so the user's position never leaves the phone | US gov, public | Existing weather; ADD alert events: Flash Flood Warning, Coastal Flood, Winter Weather/Snow Emergency language, Air Quality Alert | Trigger the flood-parking card and the snow advice from the warning, not just the forecast text | S | none | High |
| Hurricane evacuation zones/centers | `epne-qv9x` (8 zones, updated 2026-11-02), `p5md-weyf` (60 centers) | NYC ToU | Zone lookup at lock time | "Your car is in Zone 1: move before an evacuation order" during a hurricane watch | S | none | High |
| Heat vulnerability | `4mhf-duep` (184 ZCTAs, updated 2024-09-19); cooling sites `h2bn-gu9k` (271 rows, last updated 2023-05-23: stale) | NYC ToU | Low priority | Heat advice for pets in cars, cooling-site list. The cooling data is too old for a live layer; skip until refreshed | S | none | Med |
| Air quality | NYCCAS annual `c3uy-2p5r` (updated 2026-06-18); live AQI from EPA AirNow needs a key: excluded | NYC ToU | Use NWS Air Quality Alert only | Alert banner on bad-air days | S | none | Med |
| Catch basins | `2w2g-fk3i` (updated 2025-12-18) | NYC ToU | Optional | "Clogged basin" 311 link; low | S | none | Low |

Flood-parking guidance proposal: new rule class `weatherSoft` (never hard, never a statute): when a Flash Flood or Coastal Flood warning covers the borough AND the curb segment is in the Moderate stormwater map, show "park uphill or in a garage; floodwater can reach the curb here". Pair with the garage list.

---------------------------------------------------------------------------------------------------

## 8. Crowd-sourced lines (anonymous, k>=5, no plate/registration/vehicle/summons fields)

Existing server pieces: `/v1/pulse/departures` ("someone left this blockface"), `/v1/reports` (five kinds, daily-rotating reporter id, salted HMAC, hour-rounded time), `FLAGGED_MIN_REPORTERS >= 5` in `backend/api/main.py`. Nothing is deployed (L4), so these are design-ready lines, not live.

| Signal | Payload that may leave the phone | Aggregate that may be published | Rules |
|---|---|---|---|
| "Spot free now" | block-face id (segment id + side), 15-minute bucket, one-bit "free/taken", app install token | per block face and 30-minute window: share of free reports, published only when >= 5 distinct reporters in the window | No coordinates, no plate, no vehicle length; rotate reporter id daily; publish with a 10-minute delay; expire after 30 minutes; never convert into a verdict |
| "ASP moved" pulse | block-face id, date, one-bit "cars moved here" | per block-face-day count >= 5 reporters: "ASP rule seems active on this block today" (helps on suspension days that the feed missed) | Complements the emergency-suspension scrape (section 1); never relaxes a rule, only informs |
| "Sign missing/damaged/hydrant blocked" | existing report kinds | k>=5 `flagged` view feeds `verify_on_sign` notices; add the 311 cross-check (section 2) | `rule_wrong` stays a hint, never a verdict |
| Census of free spots per block | nothing new: derived from the free-now signal | monthly "typical free minutes" per block by hour | Add differential noise or round to 5; suppress cells below 5 reporters; publish under CC0 or CC BY per the owner's pending decision (Masterfile 33) |

Poisoning and linkage: a single install token must not be able to confirm a cell alone; require 5 distinct installs from different network buckets per cell (L6 is still open, so mark all outputs "crowd hint"). Add a linkage test: no output cell may map to fewer than 5 devices. Never include time finer than the window or any pre-park trail.

---------------------------------------------------------------------------------------------------

## 9. Gated, paid, or unusable (do not build)

- Waze CCP: requires an approved partnership agreement, so it is not ungated. Excluded.
- Mapillary: needs a token (Masterfile 32 already notes). Excluded unless the owner decides.
- EPA AirNow, PurpleAir, AFDC direct API (`developer.nrel.gov`): need keys. Use the data.ny.gov AFDC mirror and NWS instead.
- NYC 311 Public API, MTA Bus Time, MTA elevator feeds: need accounts or keys.
- NYC DOT traffic cameras (`webcams.nyctmc.org`): need a signed data-sharing agreement (per the DOT data-feeds page).
- Speed/red-light camera locations: not published as open data; camera violations `nc67-uf89` and tow cases `qmh3-uvgq` are banned.
- Crash persons and vehicles tables, municipal EV session tables: carry person or vehicle fields.
- Stale for a 2025-2026 live rule: film permits (last start 2026-09-02), Open Streets (ends 2025-07-31), Street Seats (2019), Cooling sites (2023), snow priority (2024, base geometry only), Bicycle shelters (17 rows, 2025-12).

---------------------------------------------------------------------------------------------------

## 10. Data-quality traps (cross-cutting)

1. Street-name matching: permits/events/film use names like "EAST 187 STREET", signs use abbreviations, `onstreetna` (pavement) is truncated, crashes have trailing spaces and NULLs (only 16,207 of 24,884 Bronx crashes have `on_street_name`). Always join on LION `segmentid`, `physical_id` or `oftcode`, not on names. When a name-based join cannot narrow by from/to, drop it (the current permit join spreads to the whole street).
2. Duplicate segments: centerline/LION has multiple rows per street (dual carriageways, one per direction); SweepNYC `physical_id` vs LION `segmentid` are different keys; 'borough' codes differ across datasets (B/X/BX/BRONX/2/'Bronx'; `sh4i-rsb8` "borough" is a DSNY district). Use per-dataset alias lists as the ETL already does for parking violations.
3. Stale feeds that look fresh: Socrata `rowsUpdatedAt` moves when metadata or the pipeline refreshes (film permits show 2026-12-01 but max start is 2026-09-02). Gate every layer on max business date, not on the update date. Manifest age labels should use that.
4. Date-window permits with no hours: never turn a date window into a 24-hour closure (0.1).
5. Time zones and formats: Socrata floating timestamps are local NYC with no zone; the DOT text feed uses `M/D/YYYY h:mm:ss`. DST edges (Nov 1 / Mar 8) shift ASP-start math: use `NycClock` only.
6. Text numerics: `speed`, `postvz_sl`, `borough` in several tables are text; casting failures silently drop rows in SoQL aggregates (`avg(speed)` errors on i4gi-tjb9).
7. No-reading sentinels: traffic speeds `status = -101` with speed 0 (32% of recent rows).
8. k-anonymity of public aggregates: public tables are already public, but any blockface aggregate we publish must be recomputed with k>=5 after joining to our own segment ids (joins can split a cell below 5).
9. Seasonal data: SweepNYC ends 2026-10-31 (likely seasonal, unverified); PlowNYC only populates during snow; Open Streets by season; farmers markets in events.
10. Rate limiting: Socrata without an app token is throttled per IP; the phone already calls closures citywide with a 6 s timeout. Add a pack-based ETL path for anything over about 5,000 rows (crashes, 311, SweepNYC) so the phone never queries a bbox that reveals its area.
11. Licensing: NYC Open Data ToU (free, attribution); data.ny.gov terms for the AFDC mirror; NWS is public domain with a required User-Agent; OSM would add ODbL share-alike (owner decision pending); the Citi Bike feed is a Lyft-run feed that the City disclaims.

---------------------------------------------------------------------------------------------------

## 11. Ranked top 15 (value to a New Yorker per unit of effort)

| # | Item | Why it is strong | Effort | Conf |
|---|---|---|---|---|
| 1 | Permit-type classification + LION join + soft/hard split (section 0.1) | Fixes a trust-damaging false alarm on about 80% of 12.5k active Bronx permits and a dead `purpose` field | S-M | High |
| 2 | Events pack from `tvpp-9vvx` with `street_closure_type` severity | Real, current, per-day closure data; "parade/fair/market tomorrow" is the top reason New Yorkers lose cars to tows | M | High |
| 3 | Hard closure finding from `i6b5-j7bu` (block level) | The only legitimate hard source; already fetched by nav | S | High |
| 4 | Flood-prone curb flag (stormwater maps `9i7c-xyvv`) + NWS Flash Flood / Coastal Flood alert trigger | Unique, life-and-property value; all free | M | High |
| 5 | Emergency/weather ASP suspension banner (DOT press-release scrape into signed overrides) | The one rule people ask about most; currently only holidays | M | Med |
| 6 | SweepNYC "broom passed" overlay (informational) | Real-time proof of cleaning, eases the "move or not" decision; keeps the sweeper-myth lock | M | Med-high |
| 7 | 311 blockface friction score + missing-sign/broken-meter notes (k>=5) | Strong trust cue; also feeds `verify_on_sign` (L39) | M | High |
| 8 | Crash hot-spot chip (segment level, k>=5) | Safety and walk-back; uses already secured data | M | High |
| 9 | EV charger layer from `bpkx-gmh7` (data.ny.gov, no key) | Fast, free, ungated; high demand; pricing shown verbatim | S | High |
| 10 | Public restrooms `i7jb-7jku` with hours and accessibility | Simple, loved feature after a long walk | S | High |
| 11 | Real-time traffic speeds into nav (`i4gi-tjb9`, filter status 0) | Live ETA improvement; the app already has a live-feed client | M | Med |
| 12 | Traffic volume counts replace the borough-hour multiplier (`7ym2-wayt`) | Replaces a placeholder with data | M | Med-high |
| 13 | Truck routes + bridge-strike warnings for commercial/tall vehicles | Prevents a costly mistake for vans and trucks | M | Med-high |
| 14 | Hurricane evacuation zone prompt (`epne-qv9x`) + NWS Air Quality Alert banner | Small, high-value safety pack | S | High |
| 15 | Crowd "spot free now" and "ASP moved" lines, k>=5 (needs deployed backend) | The differentiator, but inactive until the backend (L4) and attestation exist; ship the data-model and tests first | L | Med |

Not in the top 15 but cheap: DSNY frequencies (`rv63-53db`), pedestrian plazas (`k5k6-6jex`), pavement ratings (`6yyb-pb25`), garage license status, sidewalk defect density, Citi Bike docks.

---------------------------------------------------------------------------------------------------

## 12. Suggested notes for the canonical docs (the main session decides)

- Add a limitation: ETL permit `purpose` pick-list uses non-existent column names (live: `permittypedesc`, `permitpurposecomments`) and the permit join spreads to all segments of a street when from/to do not narrow; engine marks every active permit hard.
- Add the "gate layers on max business date" rule to section 34 (film permits stale since 2026-09-02; Open Streets ends 2025-07-31; SweepNYC ends 2026-10-31).
- Record that no open dataset publishes speed/red-light camera locations (verified 2026-12-02) so no one searches again.

Memory-derived facts used: none beyond the standing project rules supplied in the task (the no-spend, banned-ID and k>=5 rules also appear in the Masterfile).
