# Bronx CurbWatch: New York State roads (statewide, off-grid) research

Date: 2026-12-02. Research only; nothing in the repo was changed. Spend: zero. Labels: **VERIFIED** = I opened the page or ran the query this session; **INFERRED** = reasoned from verified facts or from a secondary source; **NOT VERIFIED** = could not be opened.

Baseline read from the repo (VERIFIED): `mobile/assets/nav/nyc_roads.cwg` is 9,670,376 bytes with header counts of 9,648 names, 67,581 nodes, 107,675 segments, 161,728 directed edges and 322,777 shape vertices (so about 89.8 bytes per segment). The format is CWG1: little-endian columnar arrays, one row per segment (name index, length, mph, flags, road type, lanes, truck, width, borough, snow class, zip, four house-number bounds, vertex range) plus edge arrays. `zlib -9` shrinks it to 3,603,397 bytes (37%). The loader (`road_graph.dart`) decodes the whole file into typed arrays and then builds `List<List<int>>` adjacency in RAM, so it is a one-region loader today. `build_road_graph.py` documents that the graph has no turn restrictions, lanes or signals.

---

## Executive answer

1. **Best non-OSM free base road source: NYS Streets (ITS GIS Program Office), CC0.** It is statewide, ungated, updated twice a month, has one-way, road class, ramps, bridge/tunnel levels (Zlev), address ranges and route numbers. Its weak points: "speed" is a class average (5/15/25/35/...), not a posted limit; ferries are essentially absent; no turn restrictions, lanes, tolls, seasonal or weight/height fields.
2. **Posted speed limits exist only for the state system** in the NYSDOT Roadway Inventory (68,851 features, `Posted_Speed_Limit_MPH` populated on about 65,800 of them). Use it to overlay NYS Streets on state routes, Thruway and parkways; everywhere else show "speed estimated".
3. **OSM is the only free source with turn restrictions, ferries, seasonal access, maxheight/maxweight, toll tags, maxspeed on local roads.** It is an owner decision (ODbL share-alike). I recommend the owner decide it only after the non-OSM build exists; the plan below is built so OSM can be added later as an optional overlay without redoing the format.
4. **511NY is not keyless and not ungated.** It needs a registered account plus a developer key reviewed request by request. That breaks the "free, ungated, minimal-condition" rule as written. Keyless alternatives for outside NYC: NWS `api.weather.gov` (no key, User-Agent header only), FHWA/NYSDOT WZDx feeds (check the registry), and static NYSDOT posted-bridge data.
5. **Statewide size:** about 976,000 drivable public segments statewide; outside the five boroughs about 851,000. At NYC density that is **about 76 MB raw / 28 MB gzipped outside NYC** (range 55 to 105 MB raw because rural segments are longer with more vertices). Too big for one asset; fine as 8 region packs of 1.7 to 5.8 MB gzipped each plus a backbone pack.

---

## 1. Size of a statewide offline graph on the phone

### What I counted (VERIFIED, live ArcGIS REST queries to `nysgeohub.ny.gov` NYS_Streets layer 4, 2026-12-02)

- Total segments: **1,097,726**, all status Active.
- Drivable filter (FCC A1x-A4x main roads, plus A60-A69 ramps/circles/service/ferry; excludes A5x 4WD trails 8,848 and A7x walkways/alleys/driveways/parking 81,135): **1,007,741**. Dropping private roads (JURISDICTION 14, 81,778): **975,818**.
- Five boroughs inside that 975,818: 124,863 (NYS Streets splits differently from LION's 107,675; keep LION for NYC).
- One-way: 92,905 FT + 74,704 TF = 167,609 (15.3%); 930,117 two-way.
- Zlev: 1,017,437 on surface; 79,038 at level 1 (bridges/overpasses); 567 at -1 and 10 at -2 (tunnels/underpasses).
- Road class: ACC 1-2 (interstates/major arterials) 55,795; ACC 1-3 133,332; ACC 4 137,899; ACC 5 768,713; ACC 6 57,781.
- Backbone filter (FCC A1x/A2x/A3x + ramps A60-A63): **267,805** segments.
- Thruway/Berkshire Spur jurisdiction (code 06): 9,126 segments.

### Estimate

| Item | Segments | Raw (89.8 B/seg, NYC density) | Gzipped (37%) |
|---|---|---|---|
| NYC (existing LION graph) | 107,675 | 9.6 MB (actual) | 3.6 MB (actual) |
| Rest of state, all drivable public | about 850,800 | about 76 MB | about 28 MB |
| Statewide backbone (A1x-A3x + ramps), contracted | about 267,800 raw; far fewer after merging degree-2 nodes | about 24 MB before contraction; INFERRED about 8-10 MB after | about 3-4 MB |

Honest error bar: -30%/+40%. NYC averages short blocks; rural segments are longer but curvier, and the NYS file splits at address-range changes, so the vertex-per-segment ratio is not the same. A 50,000-segment sample build is the way to replace this guess (stage 1).

Memory (INFERRED from the loader design): typed arrays are cheap (about 90 B per segment, so under 100 MB for everything), but `List<List<int>> outEdges/segEdges` and the name-key list cost far more per node in Dart. Loading all of New York State at once is not safe on a phone. Load the active region plus its neighbour, and route long trips on the backbone.

### Per-region pack design (Galaxy Z Fold 5: 12 GB RAM, 256 GB or more flash, so storage is not the limit; load time and RAM are)

Counts are VERIFIED segment counts by county; sizes are INFERRED from the density above (gz, before the +/-35% band).

| Pack | Counties | Segments | Raw MB | Gz MB |
|---|---|---|---|---|
| `nyc` (already built, LION) | 5 boroughs | 107,675 | 9.6 | 3.6 |
| `li` Long Island | Nassau, Suffolk | 174,753 | 15.7 | 5.8 |
| `hv-s` Lower Hudson | Westchester, Rockland, Putnam, Orange | 106,903 | 9.6 | 3.6 |
| `hv-n` Mid-Hudson | Dutchess, Ulster, Sullivan, Columbia, Greene | 69,737 | 6.3 | 2.3 |
| `capital` | Albany, Rensselaer, Schenectady, Saratoga, Schoharie, Montgomery, Fulton, Washington, Warren | 98,336 | 8.8 | 3.3 |
| `adk-nc` Adirondacks and North Country | Essex, Hamilton, Franklin, Clinton, St Lawrence, Jefferson, Lewis | 51,904 | 4.7 | 1.7 |
| `central` Mohawk/Central | Oneida, Herkimer, Otsego, Madison, Onondaga, Oswego, Cortland, Cayuga, Chenango, Delaware | 111,532 | 10.0 | 3.7 |
| `st-fl` Southern Tier and Finger Lakes | Broome, Tioga, Chemung, Steuben, Schuyler, Tompkins, Seneca, Yates, Ontario, Livingston, Wayne, Allegany | 95,785 | 8.6 | 3.2 |
| `west` Western NY | Monroe, Genesee, Orleans, Wyoming, Erie, Niagara, Chautauqua, Cattaraugus | 141,850 | 12.7 | 4.7 |
| `backbone` statewide contracted | all | about 268k before contraction | about 9 | about 3.5 |

Design rules:
- Same CWG1 layout with a new header magic `CWG2`: add a bounding box, a list of "portal" nodes on pack borders (same lat/lng and `NYSStreetID` in both packs) so a route can stitch two packs, and new columns (below). Keep CWG1 readable.
- Region borders cut along county lines; include a 1 km overlap strip of the neighbour so borders do not strand the user.
- Packs ship gzip-compressed in the release and are stored uncompressed on device (the loader maps typed arrays; no decompression at start). All eight regions plus backbone gz is about 33 MB; the whole set unpacked is about 90-100 MB. Trivial for the Fold's storage.
- Pack registry: reuse the existing `pack_registry.dart` idea used for parking packs, so one registry follows the position across both parking and road packs.
- Hosting: free GitHub Releases only, and only if the owner approves (already an open owner decision in Masterfile section 35). Each asset is far below GitHub's 2 GB per-file release limit (NOT VERIFIED this session; widely documented, check before building). No paid fallback. Without approval, ship only `nyc` plus the home pack inside the APK and load others from a side-loaded file picker.
- Update cadence: NYS Streets republishes twice a month; downloadable files quarterly (VERIFIED). Rebuild packs quarterly; a pack carries its build date and the app shows "road data from <month>" with a stale warning after 6 months.

---

## 2. Which regions first, and why

1. **Lower Hudson (Westchester, Rockland, Putnam, Orange) + Long Island.** Daily spill-over from the five boroughs, shares NYC toll facilities (Thruway Cuomo Bridge, Whitestone/Throgs Neck/Cross Island into Nassau), 280k segments, about 9 MB gz total. Highest user value per MB, and these packs can be tested against NYC behaviour (same tolls, same bridges).
2. **Mid-Hudson + Capital District.** I-87 Thruway corridor to Albany and the NYS Bridge Authority crossings (Bear Mountain, Newburgh-Beacon, Mid-Hudson, Kingston-Rhinecliff, Rip Van Winkle).
3. **Backbone pack (statewide).** Lets "NYC to Buffalo/Syracuse/Plattsburgh" route offline before every region is installed, with a clear message that local streets are not available there.
4. **Western + Central + Southern Tier/Finger Lakes.** The Thruway westward (I-90), Buffalo/Rochester/Syracuse.
5. **Adirondacks/North Country last, and as its own careful pack.** Sparsest data, longest gaps without signal, seasonal roads, ferry crossings on Lake Champlain, and the highest chance that "off-grid" matters. It is also the smallest pack (about 1.7 MB gz), so size is not why it is last: data quality and warnings are.

---

## 3. Turn-by-turn quality limits and warnings the app must show

What NYS Streets cannot give (VERIFIED against the data dictionary: no turn-restriction field, no lane field, no signal field; speed is "average travel speed ... not a posted limit"):

| Missing | Effect | Mitigation |
|---|---|---|
| Turn restrictions (no left, no U-turn, truck turns) | The router may send you through a banned turn. Worst in dense Hudson Valley/Long Island/Buffalo downtowns and at divided-highway median openings. | Warn at preview and during guidance. Use OSM `restriction` relations only if the owner approves OSM. Local sources: none statewide found. |
| Lanes and junction views | No "use the left two lanes". Complex interchanges (Thruway/I-90/I-87 junctions, Long Island Expressway exits) give plain "take exit" prompts. | Name the exit number and sign text from Thruway exits (CC data, below) and `HighwayNumber`/`NavigationDirection`; say "prompts do not include lane advice". |
| Signals/stop signs | ETA is optimistic through towns; no right-turn-on-red rule awareness (NYC bans it citywide; the rest of the state allows it). | Add a time penalty by road class; flag "NYC rule: no right on red" only inside the five boroughs. |
| Posted speed on local roads | Speed shown is a class estimate (66% of segments are coded 25 mph, which is wrong on most county and town roads). | Overlay `Posted_Speed_Limit_MPH` (NYSDOT inventory) on state roads; on others hide the speed badge or label it "typical". Never show a green "within limit" claim from an estimate. |
| Truck/commercial bans | Parkways ban commercial vehicles; low bridges over parkways are struck about 200 times per year statewide (VERIFIED: transportation.gov UTRC study page; the 2005-2008 numbers are old). | Default profile is passenger car; show "not for trucks" on every route; truck mode only with NBI/NYS posting data and loud caveats (section 5). |
| Seasonal and gated roads | Routes can use an unplowed or closed road (Adirondack seasonal DEC roads, state forest access roads, Whiteface highway). | Treat unknown rural class A4x/A5x roads with `GeometryAccuracy = F` as lower confidence; "avoid unpaved/low-confidence roads" toggle is default on. |
| Private road mixing | 81,778 segments are Jurisdiction 14 (private). | Exclude from routing but keep for "destination on a private road" snapping. |

Mandatory in-app wording (to add to the existing no-turn-restrictions note):
- "Routes outside New York City use state street data without turn restrictions, lanes or signals. Posted signs and signals always rule."
- "Speed limits shown outside state routes are estimates."
- "No live traffic or closures here unless the data shown says it was checked at <time>."
- Before leaving signal range: "Download this region now; offline you will get directions and your position but no traffic."

Geometry accuracy: VERIFIED field `GeometryAccuracy` T = within about 12 m of verified imagery, F = unknown. Use it to widen the map-matching tolerance on F segments.

---

## 4. Off-grid handling

### Data and routing
- Pre-downloaded packs cover routing; the app already works offline for NYC, so statewide inherits the same design.
- When no pack is installed for the current position: show the map position, heading, "No road data here. Install <region>", and offer the backbone pack.

### GPS-only and dead reckoning
- Plain GPS works without signal. The repo already contains DeadReckoning/FixRate code that is listed as not yet wired (Masterfile section 37). In the Adirondacks, tunnels (Lincoln, Holland, Brooklyn-Battery, Queens Midtown in NYC, Thruway tunnel-free) and canyon roads, GPS loss is brief; use last bearing and speed to carry the route-following position for a bounded time.
- Rule of thumb for the warning: dead reckoning on a car with no wheel-speed input drifts; limit coasting to about 30-60 seconds or 1 km (INFERRED, to be tuned on a field test) and then say "Position unsure".
- Wire the dead reckoner into a route-following snap that only moves along the current route edge, never to a parallel road.
- Add a "downloaded-only" mode that disables all network calls (alerts, weather, tolls fetch) so battery is not wasted on retries.
- Save a breadcrumb trail (local only) so the user can retrace to the last known road.

### Offline geocoding outside NYC

Options, all CC0 or US government data:
1. **Reuse the road graph as geocoder** (as NYC does today): NYS Streets carries `LeftFromAddress/LeftToAddress/RightFromAddress/RightToAddress`, parity, ZIP, municipality, plus alternate names in `AltStreetName_Tbl` (VERIFIED, data dictionary). That gives interpolated house numbers per block, free, zero extra download. Coverage of address ranges in rural areas is uneven (INFERRED; check non-null rates in the sample build).
2. **NYS Address Points** (VERIFIED: CC0, 6,588,948 points via the REST count; statewide GDB 335,946,849 bytes; updated twice monthly on the service, quarterly files). Exact rooftop-ish points. Per point I estimate 10-12 bytes (delta lat/lng, number, street index) so about 70 MB raw / 30 MB gz statewide (INFERRED). Ship per-county or per-region optional "exact address" packs, not in the first release.
3. **Census TIGER/Line** (`ADDRFEAT` address ranges) as a fall-back for town gaps. VERIFIED: 2026 vintage exists on `www2.census.gov/geo/tiger/TIGER2026/`, county ROADS zips exist (for example TIGER2025 `tl_2025_36059_roads.zip`, Nassau, 2.8 MB; Bronx 421 KB). Licence: US federal data; I did not open the Chapter 1 legal page, so "public domain" is INFERRED (same status the repo records for NBI). TIGER has no speed, one-way or turn data.
4. **NYS Geocoding Service** (VERIFIED page: `https://nysgeohub.ny.gov/arcgis/rest/services/Geocoder`, "as is", NYS addresses only, updated twice monthly). It is an online service whose rate limits and bulk-use terms are not stated; use it, if at all, as an optional online lookup, not as the offline engine. The legacy geocoders retire on November 13, 2026 per the NYS GIS page (VERIFIED), so any code must target the new service.

Recommendation: option 1 first (stage 2), option 2 as an optional download.

---

## 5. Tolls, ferries, bridges, tunnels, weights and heights statewide

### Datasets with exact names and what they hold

| Need | Source (exact name) | Verified URL | What it has | Terms / cadence |
|---|---|---|---|---|
| Thruway toll points | data.ny.gov "Thruway Toll Gantries", id `pfuu-4nqq` | https://data.ny.gov/resource/pfuu-4nqq.json (VERIFIED: 70 rows; fields name, road, milepost, lat, lng, type e.g. "Barrier Fixed Toll", "Highway Start/End Segment") | Gantry locations only, **no rates** | Licence field empty on the record; publisher NYS Thruway Authority; "As Needed"; last updated 2026-04-20. Treat as "no stated licence; ask or cite as public data" |
| Thruway exits | data.ny.gov "Thruway Interchanges and Exits", id `7jkf-259w` | https://data.ny.gov/resource/7jkf-259w.json | Exit number, sign description, milepost, route, lat/lng | Same terms note; last updated 2026-04-17 |
| Thruway rates | thruway.ny.gov toll schedule PDFs ("Toll schedules for trips on or after January 1, 2024", 2024-2027 series) | https://www.thruway.ny.gov/travelers/toll-schedules (VERIFIED) | Per-mile mainline rate by class and payer; fixed charges at Grand Island, Harriman, Yonkers, New Rochelle, Spring Valley; Cuomo Bridge gantry chart; incentive pricing at Spring Valley and the Cuomo Bridge in 2025 and 2026 | PDFs, no data feed. The "gantry rate" PDF I opened lists car per-mile $0.0447 current vs $0.0469 proposed 1/1/24 for NY E-ZPass, and the Cuomo Bridge 2L $6.25 (1/1/24) rising to $7.75 (1/1/27), but those PDFs are labelled "current and proposed" and I could not map each number to a date with certainty. **Rates must be re-read by a person before use** (the app already has a "rates read on <date>" convention). Direction and exact fixed-gantry amounts: NOT VERIFIED |
| NYS Bridge Authority (Bear Mountain, Newburgh-Beacon, Mid-Hudson, Kingston-Rhinecliff, Rip Van Winkle) | nysba.ny.gov toll rates | https://nysba.ny.gov/toll-rates (VERIFIED page exists) | The cached page I fetched still says "May 1, 2020 through April 30, 2021", Class 1 $1.35 E-ZPass / $1.75 cash. Search results show newer reminders (rates effective May 1, 2022 and May 1, 2023 PDFs). Current 2026 rate NOT VERIFIED | Page is stale, so a person must read the live schedule |
| Port Authority crossings | panynj.gov Truckers' Guide (Apr 2026) | https://www.panynj.gov/content/dam/bridges-tunnels/truckers-guides/Truckers%20Guide_Eng_Apr%202026.pdf (VERIFIED) | Effective January 4, 2026; "tolls are collected only entering New York"; heights: GWB 13'6", Lincoln 13', Holland 12'6", Goethals 13'6", Outerbridge 13'6", Bayonne 13'6"; widths; truck rates only | Car rates are on other PA pages: not verified |
| MTA B&T | existing repo `tolls.json` (2026-01-04 rates) | n/a | NYC facilities | Already built |
| Niagara/St Lawrence/Thousand Islands international bridges | separate authorities (Peace, Rainbow, Whirlpool, Lewiston-Queenston, Thousand Islands, Seaway) | not opened | Tolls and customs | NOT VERIFIED; list as "tolls not modelled" with a plain message |

Tolls plan: model the Thruway as distance charges between entry and exit gantries only after a person transcribes the current 2026 schedule from the PDFs into a small JSON with a read date, as was done for NYC. Until then, show "Thruway tolls apply; amount not calculated". Per the toll-direction rule in Masterfile section 35, never print an amount from a not-yet-direction-verified facility without the existing caution.

### Ferries (important gap)

- **NYS Streets does not hold ferries in practice.** VERIFIED: only 2 features carry ferry FCC codes (A65/A66/A68/A69), and both are named "Kendall Road" in Schuyler County with code A68, i.e. mis-coded. The dictionary defines the codes but the data is not populated.
- Candidate: **BTS NTAD "Ferry Routes" and "Ferry Terminals"** (VERIFIED existence on Data.gov; ArcGIS FeatureServer `https://services.arcgis.com/xOi1kZaI0eWDREZv/ArcGIS/rest/services/NTAD_Ferry_Routes/FeatureServer`). BTS is a federal agency, so US-government terms are INFERRED (I did not open the licence page). Schedules, vehicle capacity and fares are not in the national file (INFERRED); National Census of Ferry Operators exists (https://www.bts.gov/NCFO).
- Relevant NY car ferries to hand-enter as a short curated list (names are well known; schedules and fares NOT VERIFIED here): Lake Champlain crossings (Essex-Charlotte, Burlington-Port Kent, Grand Isle-Plattsburgh), Cross Sound and Bridgeport-Port Jefferson (Long Island), Shelter Island North and South ferries, Fire Island passenger ferries, Staten Island Ferry (passenger only). The app should treat a ferry as a "manual connection" with a warning "schedule and fare not included, check the operator", and allow "avoid ferries" as a default-on exclusion in the first release.

### Bridges, tunnels, clearances, weight posting

- **Bridges/tunnels as geometry:** NYS Streets Zlev (1+ bridge/overpass, negative tunnel) and FCC "in tunnel" sub-codes (VERIFIED in dictionary).
- **Weight posting:** data.ny.gov "Posted and R-Posted Bridges in New York State", id `cg63-e3dc` (VERIFIED page: publisher NYSDOT Engineering Division Office of Structures, "Daily" posting frequency in the metadata, locates Load-Posted, R-Posted and Other-Posted bridges; the record is a hyperlink to a viewer page, so it is not a downloadable table I could confirm). Licence field blank.
- **Bridge condition:** data.ny.gov "Bridge Conditions, NYS Department of Transportation", id `wpyb-cjy8` (VERIFIED page; CSV/JSON download; I could not confirm a clearance column).
- **Vertical clearance:** FHWA National Bridge Inventory, latest 2025 (VERIFIED), file pattern `https://www.fhwa.dot.gov/bridge/nbi/2025/delimited/NY25.txt` (this URL is already cited in `clearances.json` in the repo). FHWA states "NBI data should not be used for route clearance purposes", bridges are inspected about every 24 months. Therefore truck/over-height routing may only ever say "possible low clearance, check signs".
- **State height-restriction list:** the 511NY map description mentions truck height and weight restrictions (VERIFIED from the page metadata), but the feed behind it is key-gated.
- **HPMS** (FHWA): NOT VERIFIED (the fetch of the FHWA page was blocked). From general knowledge it is public-domain federal data with `speed_limit`, `through_lanes`, `f_system`, `facility_type` (one-way flag), `structure_type` (bridge/tunnel) and `toll_charged` fields for federal-aid roads only. Treat as optional cross-check; NYSDOT Roadway Inventory already carries the same posted speed for state roads.

### Seasonal closures
No statewide seasonal-closure dataset was found. VERIFIED only that DEC publishes bulletins about seasonal access roads and mud-season closures and the Prospect Mountain Veterans Memorial Highway closure (press releases on dec.ny.gov). These are news posts, not data. Plan: a small hand-kept list of the known seasonal highways (Whiteface Veterans Memorial Highway, Prospect Mountain Highway, DEC seasonal access roads) with "closed in winter, check before going" and an exclusion in routing for DEC-class access roads (not in the graph anyway).

---

## 6. Traffic, closures, weather outside NYC

| Feed | Key? | Verified facts | Fit with the no-spend, ungated rule |
|---|---|---|---|
| 511NY Developer API (`https://511ny.org/api/getevents`, getcameras, getmessagesigns, getalerts, getwinterroadconditions) | **Yes, free key from a registered 511NY account; request reviewed case by case** | The official 511NY developer pages are JavaScript apps that returned no text to my fetchers. Verified only via secondary sources (Fibric listing and dltHub docs, both read this session): five endpoints, XML/JSON, throttle 10 calls per 60 seconds, each call returns the whole state, no fee, "Developer's Access Agreement" allows redistribution with source integrity preserved and branding rules, availability and accuracy can change daily, posted signs supersede the feed | Fails "keyless". It is free, but gated by an approval step and a per-key rate limit; shipping a key inside an app is not permitted by normal practice and would need a proxy (a server, which the project has not chosen). Owner decision. Re-read the official agreement before applying |
| data.ny.gov "511 NY Events: Beginning 2010" | No | Listed on Data.gov (VERIFIED search result); historical archive, not live | Useful for analysing which roads close often, not for live closures |
| WZDx (Work Zone Data Exchange) | Some feeds need keys | Registry exists, licence is US Government Works (VERIFIED); whether it lists a New York feed and whether a key is needed: NOT VERIFIED (the feed rows were not in the page text) | Check the registry CSV before planning. If NY is listed keyless, it is the best live closures source |
| NWS API `https://api.weather.gov/alerts/active?area=NY` | **No key**; User-Agent header required, key may be introduced in the future | VERIFIED page: free, no stated limits beyond "reasonable", rate-limit retry after about 5 s | Fits the rules. Needs a generic User-Agent, not the owner's personal contact details |
| NYS Mesonet | not checked | NOT VERIFIED | Possible later for road-weather stations |

Plan for outside NYC in release 1: NWS alerts (keyless) and the static data above; the app must say "traffic and closures are not checked here" instead of implying "no closures". If the owner later accepts a key (511NY), cache the whole-state response once per five minutes through a free-tier proxy (the project has not approved any backend; this is an owner decision) or let each phone call it under its own personal key (unrealistic for ordinary users).

---

## 7. Staged build plan (effort sizes: S = under a day, M = 1-3 days, L = about a week, XL = multi-week)

| Stage | Work | Effort |
|---|---|---|
| 0 | Owner decisions (below) and a 50k-segment sample build from NYS Streets, to replace the size guess and to count rural address coverage | S |
| 1 | `tools/nav/build_nys_graph.py`: read `Streets.shp.zip` (VERIFIED 163,667,961 bytes) or page the REST layer (max 5,000 per query); drivable filter above; direction rule (`OneWay` FT/TF; verify the digitisation convention with the same antiparallel test used for LION); Zlev handling so bridges do not connect to roads below; name table from `CompleteStreetName` plus alternates; speed class from `SPEED` flagged guessed (existing flag bit0); road type from FCC; output per-region CWG2 packs. Requires GDAL or pyshp; the repo's tools use only the standard library, so allow a pure-Python DBF/SHP reader | L |
| 2 | Pack registry and loader for roads (borrow `pack_registry.dart`), portal-node stitching, lazy loading of the active region plus one neighbour, backbone pack | L |
| 3 | Speed overlay from NYSDOT Roadway Inventory (join on position and route name; 68,851 features), Thruway and parkway recognition from `JURISDICTION` 06 and `Shield` | M |
| 4 | Offline geocoding from the graph's address ranges and alternate names; ZIP and town ranking | M |
| 5 | Off-grid features: dead-reckoning wiring (already coded), downloaded-only mode, region-missing prompts, stale-pack warning | M |
| 6 | Tolls: person transcribes Thruway, NYS Bridge Authority and Port Authority car rates into `tolls_nys.json` with read dates; gantry/exit matching using `pfuu-4nqq` and `7jkf-259w`; extend the router's toll model from "borough entered" to "named facility crossed" | L |
| 7 | Ferries and seasonal list: curated JSON, "manual connection" display, avoid-ferries default | M |
| 8 | NWS alerts (keyless), WZDx if a keyless NY feed exists | M |
| 9 | Warnings, strings and credits (all seven app languages need review), Data Layers Lab entries | M |
| 10 | Optional OSM overlay (turn restrictions, maxspeed, ferries, seasonal access, maxheight/maxweight) if the owner approves ODbL | XL |
| 11 | Field tests on a real phone in the Hudson Valley and Adirondacks (nothing here has ever run on a device) | L |

---

## 8. Licensing and attribution text

| Source | Licence/terms (as verified) | Attribution text I would use |
|---|---|---|
| NYS Streets and NYS Address Points | VERIFIED: "Access to NYS Streets is governed by Creative Commons 0 (CC0)." Same for Address Points | "Street and address data: New York State Office of Information Technology Services GIS Program Office, NYS Streets and Address Points (CC0). Not endorsed by New York State." Attribution is not legally required under CC0 but is good practice |
| NYSDOT Roadway Inventory | No terms stated on the service (copyright field blank; accessInformation blank) | "Posted speed limits on state routes: NYSDOT Roadway Inventory." Ask NYSDOT in writing for terms before release, or use as "public record data" with a disclaimer; flag as an owner decision |
| Thruway datasets | Licence field blank on the data.ny.gov records; attribution field reads "NY State Thruway Authority" | "Thruway locations: New York State Thruway Authority via data.ny.gov." |
| NYSDOT posted and condition bridge datasets | Licence blank; attribution "New York State Department of Transportation" | "Bridge postings: NYSDOT via data.ny.gov. Postings change; signs rule." |
| FHWA NBI | US federal data, public domain (repo already records this); FHWA: "NBI data should not be used for route clearance purposes" | "Bridge clearances: FHWA National Bridge Inventory 2025. Not for route clearance; check posted signs." |
| TIGER/Line (if used) | INFERRED public domain | "Contains data from the US Census Bureau TIGER/Line Shapefiles." |
| NWS | Free, open data | "Weather alerts: National Weather Service." |
| 511NY (if ever approved) | Developer's Access Agreement: tag line "powered by 511NY" encouraged, logo rules, no altering or implying endorsement; secondary source only | "Powered by 511NY" (exact approved wording from the agreement) |
| OSM (only if approved) | VERIFIED: attribution of OpenStreetMap and ODbL notice required; "If you alter or build upon our data, you may distribute the result only under the same license." | "Road data (c) OpenStreetMap contributors, available under the Open Database Licence (ODbL), https://www.openstreetmap.org/copyright" |
| GitHub Releases pack hosting | Not a data licence; owner decision | n/a |

State disclaimer to show in credits: NYS Geocoding Service terms say data is provided "as is" with no guarantee (VERIFIED); mirror that for our own routing: "Routing is guidance only."

Add to the credits screen a "Data from" list with the build date of each pack.

### OSM honestly evaluated (owner decision, not recommended as the base)

For: only free source with turn restrictions, lane counts, maxspeed on local roads, ferry routes with schedules, `access=seasonal`/`winter_road`, `maxheight`, `maxweight`, `toll=yes`, ford/unpaved surface tags, and strong rural coverage. A New York State extract from Geofabrik exists (I could not open the Geofabrik page: robots rule blocked the fetcher and a header request returned nothing, so file size and update date are NOT VERIFIED; I estimate several hundred MB for the full PBF, INFERRED).

Against: ODbL share-alike. The honest reading: if the app ships a database derived from OSM, that derived database must be offered under ODbL (people could ask for it, and our packs would need to be published openly). A route result shown on screen is generally a "produced work" (attribution only), but the packs themselves are a derivative database. This sits uneasily with the owner's earlier stance of "no creative work may be shared or used externally" for personal creative work, though that covers his own creative work, not road data. It also interacts with mixing: the ODbL requires the combined database to be share-alike if OSM and NYS Streets are merged into one pack; keep OSM data in a separate overlay pack so the CC0 packs stay unencumbered. I am not a lawyer; the Masterfile already lists OSM as an owner decision and a lawyer review as an owner item.

Recommended owner posture: do not rely on OSM for v1 statewide; decide separately about an optional OSM overlay pack that carries only restrictions, ferries and seasonal tags.

---

## 9. Risks and owner-decision list

### Risks
1. **Wrong turns.** No restrictions or lanes: the biggest quality gap. Mitigation is honest warning plus later OSM overlay.
2. **Speed class guess.** 66% of statewide segments are coded 25 mph; ETAs on rural roads will be off, mostly pessimistic on long county roads and optimistic through towns. Needs posted-speed overlay and field calibration.
3. **Ferries and seasonal roads are not in the data.** A route may cross a lake by an absent ferry or use a closed road; default exclusions and warnings are essential.
4. **Toll accuracy.** Thruway rates are in PDFs and labelled "current and proposed"; NYS Bridge Authority's page cache is years old; direction is unverified for several facilities. Never present as exact.
5. **Memory and load time.** Not measured on any phone; the loader's `List<List<int>>` will not scale to the whole state.
6. **Data defects.** Zlev errors can create false bridge connections; "dirt roads" and private roads in rural areas; 154 segments with no county, one segment in Fairfield (Connecticut) in the NY file.
7. **Legal/terms gaps.** NYSDOT inventory, Thruway and bridge datasets have no licence stated on the record; only NYS Streets/Address Points are explicit CC0.
8. **Endpoint churn.** The legacy NYS geocoders retired on 2026-11-13; ArcGIS service paths have moved before (several hostnames appear in search results: `gisservices.its.ny.gov`, `gisservices-np.its.ny.gov`, `nysgeohub.ny.gov`). The downloadable ZIPs on `gisdata.ny.gov` were reachable and dated 2026-09-30 (Streets) and 2026-10-16 (Address Points GDB); prefer those over the REST service for builds.
9. **Nothing has been run on a device;** all numbers above are desktop-side.

### Owner decisions needed
1. Approve GitHub Releases as pack host (free, no paid fallback), or restrict v1 to bundled/side-loaded packs.
2. OSM/ODbL: no for v1 base (recommended); yes or no for an optional separate overlay pack later.
3. 511NY: accept a gated key (free, approval, 10 calls per 60 s) or stay with keyless NWS and static data only.
4. Whether to contact NYSDOT, the Thruway Authority and the NYS Bridge Authority for written terms and current rate sheets.
5. First-release region set (my proposal: Lower Hudson, Long Island, Mid-Hudson, Capital, backbone).
6. Whether to ship the optional exact Address Points packs (about 30 MB gz statewide, INFERRED).
7. Default vehicle profile: passenger car only for v1 (recommended), truck mode later with the NBI caveat.
8. Whether ferries are out of v1 (recommended) or hand-curated.
9. Whether to rename the app scope in the store listing (statewide navigation raises the Play navigation review bar; unchanged owner item).

### Facts learned this session worth saving to project memory
- NYS Streets counts and filters above (1,097,726 segments; 975,818 drivable public; ferries mis-coded; speed is class-average).
- 511NY is keyed and approval-gated; NWS is keyless.
- NYSBA toll page cache shows 2020-21 rates (stale).
