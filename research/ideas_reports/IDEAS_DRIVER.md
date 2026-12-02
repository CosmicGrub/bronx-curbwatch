# Bronx CurbWatch: driver / street-operations ideas audit

Author lens: veteran NYC driver, for-hire and delivery-truck operator. Read-only audit; no repo file was edited. Date 2026-12-02.
Scope read: docs/MASTERFILE.md (sections 3, 22, 27, 32-35), mobile/lib/core/nav/* (tolls, conditions, live_feeds, clearance, vehicle_profile, router), core/engine/rule_evaluator.dart, backend/data/asp_calendar.json, research/NAV_TIER_LADDER.md. Nothing in the app has run on a device; every "exists" below means "exists in code".

Hard constraints applied to every idea: free and ungated data only (a free no-card account counts as "minimal condition", flagged); NO paid services; NEVER datasets nc67-uf89 or qmh3-uvgq (plate/summons); only anonymous k>=5 aggregates leave the phone; no backend is hosted today (Masterfile "no spend" rule), so anything needing a server is marked "needs host".

Legend: Effort S (<= 2 days), M (about a week), L (more than a week). Privacy risk: None / Low / Med / High. Confidence = confidence the data really exists as described: Verified (I fetched it 2026-12-02), Likely (stated in Masterfile or by an official page, not re-fetched), Unverified.

---------------------------------------------------------------------
## 1. What a driver sees today (gap read, from code and Masterfile)

Strong already: offline curb-rule engine (No Stopping > No Standing > No Parking > loading > meter > ASP), 15 ft hydrant mask, 5-minute grace, 2026-2027 ASP/holiday calendar bundled (91 entries, MAJOR vs ASP_ONLY distinction, matching DOT's rule that only major holidays suspend meters), truck overnight 9p-5a rule with IBZ exemption, parkway commercial ban flag, sweeper-myth lock, ACE corridor flag (4 routes only), offline citywide router with one-way awareness, tolls (9 MTA crossings + Manhattan congestion toll, E-ZPass vs mail, Fastest/Balanced/Avoid), closures feed (i6b5-j7bu), NWS weather class, rush-hour factor by borough/hour, truck clearance check vs NBI/posted heights, speed limit display.

What a working driver would notice missing, in the order it bites:
1. Navigation does not know the parking side: arriving at the destination ends in "Park here" but the route never chooses the approach that lands on the legal side or avoids a street that is mid-sweep.
2. Weather and emergency ASP suspensions (snow, flood, heat) are not in the calendar and need the 311 API key (Masterfile row 49). Drivers learn this from @NYCASP and 311 at 7 a.m.
3. Router has no turn restrictions, no signal data, no bus-lane/ACE-aware time penalty, no truck-route preference (it only checks height), no parkway commercial ban in routing, no "no left turn" or one-way-grid shortcut logic beyond centerline direction.
4. Bridge/tunnel choice is toll-price only. A New Yorker chooses by queue: free Harlem River bridges vs RFK vs Triborough approach vs Willis/Third Ave vs Cross Bronx; the app has no per-crossing delay model although historical hourly crossing counts exist (see D2).
5. No incident/hazard layer; no film-shoot / parade / street-event layer in nav (events dataset tvpp-9vvx and film permits tg4x-b46p are only in Masterfile 27 recommendations).
6. No garage/lot fallback or EV/gas help; no tow-pound flow.
7. ACE list is incomplete (Masterfile 27.2: Bx2,3,5,6-SBS,7,9,11,12-SBS,15,17,19,20,21,22,28,35,36,38,41-SBS are on the ACE page; app flags 4 routes).
8. Industrial-zone rectangles are hand-drawn and change a truck verdict (27.1).

---------------------------------------------------------------------
## 2. Verified data ledger (what I actually fetched today)

| Source | ID / URL | What I saw | Gate |
|---|---|---|---|
| NYC truck routes | NYC OD jjja-shxy | Bronx: 5,952 segments; fields routetype (Through 2,148 / Local 3,804), truckroute, restrictio, ltdlocal, segmentid (LION key), nyc_reg; updated 2026-03-02 | none |
| Bridge strikes | NYC OD jdn9-td9w | 252 Bronx rows with lat/lon, street, cross street, truck_route YES/NO, struck_overpass; updated 2026-12-02 | none |
| Weigh in Motion (from 2025) | NYC OD 4fwc-j3vn | exists, updated 2026-11-25; contents not inspected | none |
| VZV Speed Limits | NYC OD 5mad-ntua | field postvz_sl: 25 mph on 115,394 segs, 20 on 4,990, 15 on 249, 10 on 136, 30-50 on the rest | none |
| VZV Turn Traffic Calming | NYC OD sm2x-35i7 | points with treatment (e.g. "Right Turn Wedge"), completion date | none |
| DSNY Snow Priority | NYC OD sh4i-rsb8 | segments with snowpriority letter (V, C ...), updated 2024-02-06 (stale) | none |
| Street closures by block | NYC OD i6b5-j7bu (in use) | exists, updated 2026-11-30 | none |
| Permitted events | NYC OD tvpp-9vvx | event_type, borough, start/end, street_closure_type, precinct; updated 2026-12-01 | none |
| Film permits | NYC OD tg4x-b46p | updated 2026-12-01 | none |
| Open Streets | NYC OD uiay-nctu | street, from/to, weekday open/close hours, start/end dates | none |
| Bus lanes local | NYC OD ycrg-ses3 | updated 2026-04-06 | none |
| DOT traffic speeds | NYC OD i4gi-tjb9 (in use) | live rows (link_id, speed, travel_time, status, data_as_of 2026-12-02 07:13) | none |
| MTA B&T hourly crossings | data.ny.gov ebfx-2m7v | per facility, direction, payment method, vehicle class, hourly traffic_count; updated 2026-12-01 | none |
| CRZ vehicle entries | data.ny.gov t6yz-b64h | per 10-minute block, detection_group (e.g. Brooklyn Bridge, Hugh L. Carey Tunnel), crz_entries, excluded_roadway_entries; updated 2026-11-26 | none |
| CBD geofence | data.ny.gov srxy-5nxn | exists (2025-06-26); geometry not inspected | none |
| Alt fuel stations NY | data.ny.gov bpkx-gmh7 | station, address, lat/lon, fuel type, access hours, status; updated 2026-12-01 | none |
| DCWP licensed garages | NYC OD w7w3-xahh, business_category "Garage & Parking Lot" | 2,788 licenses citywide; Bronx rows carry lat/lon and "Vehicle Capacity: N" in detail | none |
| Parking regulations / meters | nfid-uabd, e7yp-wx55, 693u-uax6 | in Masterfile and catalog; updated daily to 2026-12-01 | none |
| ASP | nyc.gov DOT ASP page | per-year .ics + PDF, 311, Notify NYC, @NYCASP, email; page mentions NO API. Meters suspended only on the six major holidays; other holidays suspend street cleaning only | none |
| Speed cameras | DOT speed camera FAQ | 24/7 year round, ticket when more than 10 mph over, $50, up to 750 school zones, NO location list published | none |
| Right turn on red | 311 KA-01354 | "illegal in NYC except certain Staten Island intersections with a sign". The page says nothing about LEFT on red | none |
| Parkway commercial ban | DOT parkway-restrictions page | banned: Belt, FDR, Henry Hudson Pkwy north of 59th to county line, Cross Island, Jackie Robinson, Bronx River, Hutchinson River, Mosholu, Pelham, Ocean, Korean War Vets, Grand Central (with a single-unit exception). "Commercial" is not defined on the page (pickups/vans unresolved) | none |
| Tow pounds | NYPD towpound page | Bronx: 2444 Exterior Street, 10468, M-F 8a-8p, Sat 8a-3p, closed Sun; Brooklyn Navy Yard (Sands/Navy St); Queens 31-22 College Point Blvd; all closed on the six major holidays. No Manhattan or SI pound listed; fees and documents not on that page | none |
| Overnight truck parking pilot | DOT parktruck page | Hunts Point, Flatlands/Fairfield, Maspeth; 24h metered in 8-hour blocks via ParkNYC (answers Masterfile 27.6 "does the pilot still run": the DOT page still lists it, current status otherwise unconfirmed) | none |
| DOT live cameras | DOT datafeeds page | nyctmc.org cameras require emailing tmcdot@dot.nyc.gov and a data-sharing agreement: NOT ungated | gated |
| 511NY | 511ny.org developers | key/registration required (free, but gated) | gated |
| 311 ASP status API | api-portal.nyc.gov (Masterfile row 49) | needs a key | gated |

Trap found while verifying: NYC OD kj7g-u4gp ("EV Charging Data - Municipal Lots and Garages") contains per-session driver_id and id_tag columns. Do not ingest it; use bpkx-gmh7 for charger locations.

---------------------------------------------------------------------
## 3. Ideas

Conventions: Hook = existing module it plugs into (paths under mobile/lib/ unless stated). "Needs host" = needs a hosted backend, which the project does not have; each such idea also states its offline form.

### A. Alternate-side parking, suspensions, street cleaning

**A1. ASP "tonight / tomorrow" morning card and move-by alarm tied to the real calendar**
- Feel: the 7 a.m. "is it on today?" answered before the driver asks, with the exact move-by time and what is legal after.
- Hook: core/models/asp_calendar_data.dart, override_state.dart, notifications; rule_evaluator.nextAspWindow; car-screen parking surface. Mostly exists; the add is a proactive daily push for the locked car ("ASP tomorrow 8:30-10, you have to move by 8:25").
- Data: bundled official calendar (generated from DOT, verified source exists with .ics per year). Offline.
- E: S. Privacy: None. Confidence: Verified (calendar), Likely (UI gap).

**A2. Emergency suspension capture without a key**
- Feel: snow and flood days are exactly when drivers get burned; the bundled calendar cannot know them.
- Hook: core/sync (new small fetcher), override_state.
- Data: honest answer is there is no ungated machine feed. Options: (1) the 311 API (key, free but gated, Masterfile row 49); (2) Notify NYC and @NYCASP are human channels; (3) infer from the NWS alert already fetched (live_feeds.dart) and show "Snow/Flood alert active: ASP is often suspended, confirm on 311" with NEVER a hard "legal" verdict. Do option 3 now.
- E: S (option 3). Privacy: None. Confidence: Verified (no API on the DOT page), option 3 Likely.

**A3. "Moving the car" planner (the double-park habit, done safely)**
- Feel: the 90-minute dance is the single most New York parking ritual. The app should help with it but must not bless double parking.
- Hook: rule_evaluator (ASP window), session_controller, destination_ranker.
- Behavior: when the ASP window starts, rank the nearest blocks whose side is legal for the window length (the opposite side if its ASP window does not overlap, an unrestricted block, a meter), show a "flip side" suggestion and a countdown; show a plain line "Double parking is not a legal substitute; blocking a bus lane or stop can be camera-ticketed (ACE)". The DOT ASP page is silent on double parking, so no legal claim beyond that.
- Data: curb pack + ASP windows already in the app.
- E: M. Privacy: None. Confidence: Likely.

**A4. Both-sides ASP map for the whole block ("which side is clean today")**
- Feel: drivers circle until they find the side not being swept.
- Hook: map layer on the existing curb-side verdicts (Layers tab); ranker.
- Data: nfid-uabd signs via the pack. Offline.
- E: M. Privacy: None. Confidence: Likely.

**A5. Sweeper-pass hint (low value, optional)**
- SweepNYC c23c-uwsm has only physical_id plus date_visited (2024 rows seen), i.e. a visit log, not a schedule. Do not promise anything from it. Confidence: Verified it is thin. Recommend skip unless the owner wants a "last swept" curiosity line.

### B. Double parking, commercial loading, hydrants, bus stops, bike lanes, daylighting

**B1. Commercial loading "clock" with the real limits per block**
- Feel: delivery drivers live by Commercial Loading Only windows, 3-hour commercial meter limits, and "no commercial vehicles" blocks. Today the app has a 3 h cap constant and a mission model (active loading, 2 h).
- Hook: rule_evaluator mission "active loading", sign parser categories.
- Data: nfid-uabd sign text; Masterfile already parses commercial loading. Gap: the DOT parktruck page lists rule section titles only, so I could not independently confirm the 3-hour figure from that page; keep the constant labeled "check the sign".
- E: S. Privacy: None. Confidence: Likely (rule text unverified).

**B2. Loading-zone finder for a destination address**
- Feel: "where do I stop my truck to deliver to 3rd Ave and 149th?".
- Hook: destination_ranker + features/nav arrival; arrival plan for mission "active loading".
- Data: nfid-uabd signs and meters (e7yp-wx55 block faces). Offline.
- E: M. Privacy: None. Confidence: Likely.

**B3. Hydrant-aware arrival warning with the 15 ft ruler**
- Feel: the most common avoidable $115 ticket; drivers misjudge 15 ft.
- Hook: the engine already has the hydrant mask; add an on-screen "your car end is 11 ft from the hydrant" using vehicle length and the hydrant point dataset already secured (Masterfile 32). Include the pending corner-clearance bill only as "pending (Intro 511-2026), not a rule today".
- E: S. Privacy: None. Confidence: Likely.

**B4. Full ACE/bus-lane layer with per-route warning vs fining status**
- Feel: the app tells a driver "this bus will photograph you in 2.5 minutes at a stop, 5 in a lane" before they do it.
- Hook: core/transit/transit_context.dart (already reads status table), engine ACE flag, map Zones.
- Data: ki2b-sg5y (route status), ycrg-ses3 (bus lanes, updated 2026-04-06), bus stops 2ucp-7wg5 / gkb8-hn5i (Bus Stop Assets, updated 2026-11-30). Thresholds from DOT page per Masterfile 27.2. The exact bus-stop no-standing length in feet is NOT in any source found (27.6): show "caution zone", not a measured rule.
- E: M. Privacy: None. Confidence: Verified (datasets), Likely (thresholds).

**B5. Bike-lane / protected-lane curb warning on arrival**
- Feel: drivers get tickets for "just a minute" in a painted lane; delivery drivers know the lane is the loading zone in practice, the law says otherwise.
- Hook: bike routes mzxg-pwib (already secured, updated 2026-07-24) into the engine as No Standing for stopping in a bike lane (confirm rule wording before shipping, as Masterfile 34 already says).
- E: S. Privacy: None. Confidence: Likely.

**B6. Intersection daylighting / corner caution as "pending", never as rule**
- Hook: engine citation list. Masterfile 27.2 already states the 20 ft corner ban is not NYC law today. Idea is limited to a clearly labeled "pending" notice so the app does not teach a false rule. E: S. Privacy: None. Confidence: Likely.

**B7. Pedestrian-ramp / crosswalk blocking caution**
- Data: e7gc-ub6z (Pedestrian Ramp - Program Progress, updated 2026-12-01). Replaces the 2021 ramp set per Masterfile 34. Hook: curb fit and inspector. E: S. Privacy: None. Confidence: Verified (exists).

### C. Speed, school zones, cameras, turns

**C1. Honest "25 mph unless posted" speed layer with real posted exceptions**
- Feel: drivers know 25 is the citywide default (since 2014) and 20 near schools on many streets. Showing the actual limit as you drive is the feature a New Yorker pays attention to.
- Hook: features/nav speed-limit display (hides default guesses today); road_graph attributes.
- Data: VZV Speed Limits 5mad-ntua. I verified values 10/15/20/25/30...50 exist (5,375 segments below 25 mph citywide). Whether 20 = school zone is not stated in the data: label "posted 20", not "school zone".
- E: S. Privacy: None. Confidence: Verified (data), Unverified (school-zone meaning).

**C2. School-zone camera notice, done honestly**
- Truth: cameras run 24/7 year round, ticket above limit +10, $50, up to 750 zones; DOT publishes no camera list (verified FAQ; same finding as Masterfile 35). So: no map of camera points, ever claim exactness.
- Hook: nav speed bar. Show "School speed zone: cameras 24/7" only where a School Safety Zone geometry exists AND the limit is 20 or 25 near a school building point. School building points: School Zones 2024-2025 layers cmjf-yawu, t26j-jbq7, ruu9-egea are DOE ADMISSION zones (catchment areas), NOT speed zones. Do not use them. A safe proxy is unverified; say so.
- E: S for the wording, L for any real geometry. Privacy: None. Confidence: Unverified for geometry.

**C3. Turn-on-red guard in the voice and the car screen**
- Feel: tourists and Jersey drivers get ticketed; locals never turn on red.
- Behavior: when nav says "turn right" and the light cannot be known, add nothing (the app has no signal data). The idea is educational and for trucks/rideshare: a one-time "No turning on red in NYC unless a sign says so" card in onboarding and in the arrival tips. Fact verified for RIGHT on red (311). LEFT on red from one-way to one-way: the NY State rule differs outside NYC and I could not confirm the NYC left-on-red rule from the 311 page; mark as Unverified and word it "turns on red are prohibited unless signed" only after a legal check.
- E: S. Privacy: None. Confidence: Verified (right), Unverified (left).

**C4. Turn-restriction honesty: "no left" hints from calming data**
- sm2x-35i7 holds turn-traffic-calming points (right-turn wedges etc.). It does not hold no-left-turn signs. Use only to add a small turn cost at wedge sites. Masterfile NAV ladder says open data covers about 2% of Bronx segments for turn restrictions; keep the "we don't know" statement in the UI. E: S. Privacy: None. Confidence: Verified (dataset), Unverified (coverage).

### D. Bridges, tunnels, tolls, congestion zone, corridors

**D1. Free-bridge-first crossing chooser**
- Feel: the whole Bronx-Manhattan argument is free Harlem River bridges (Willis Ave, Third Ave, Madison Ave, 145th St, Macombs Dam, University Heights, Broadway) vs tolled RFK/Triborough. The tolls feature handles price, not "the free bridge is a 12-minute detour that saves $7.46".
- Hook: core/nav/tolls.dart (balanced mode already trades money for time), router extraCost. Show "Free route: +9 min, saves $7.46 E-ZPass" as a one-tap alternative.
- Data: tolls bundled (agency rates read 2026-12-02 in Masterfile); the free bridges are just ungated centerline edges. Offline.
- E: S. Privacy: None. Confidence: Likely.

**D2. Crossing queue prior from MTA hourly counts**
- Feel: "RFK northbound Friday 5 p.m. is a parking lot; Whitestone is lighter" without live data.
- Hook: conditions.dart TrafficModel (currently borough-level and thin in the Bronx, "about two dozen links"); add per-crossing hour-of-week factors.
- Data: ebfx-2m7v (verified fields: facility, direction, hour, traffic_count). Counts are volume not delay, so convert to a relative load index and label "typical busy", never "delay minutes".
- E: M. Privacy: None. Confidence: Verified (data), Unverified (volume maps to delay).

**D3. Congestion-zone entry decision card ("$9 now vs wait until 9 pm")**
- Feel: rideshare/for-hire and delivery drivers want the cheapest legal entry time and to know the once-a-day cap and tunnel credit.
- Hook: tolls.dart CongestionPricing (already has peak windows, overnight price, tunnel credit). Add a pre-trip card; show "cost if you start after 9 pm weekday: $2.25 (E-ZPass)", the daily cap note, and the FDR/West Side Highway exclusion already noted in Masterfile 35.
- Data: bundled rates; re-verify before each release (Masterfile already requires).
- E: S. Privacy: None. Confidence: Likely.

**D4. Replace the fitted "60th Street line" with the official geofence**
- Hook: conditions.dart CongestionZone.fromGraph (least-squares fit to 60th St). Replace by MTA CBD Geofence srxy-5nxn polygon, including the excluded roadways (FDR, West Side Highway). The fit mis-states entries at the river edges and ramps; it changes a price shown to the driver.
- Data: srxy-5nxn (exists; geometry not inspected). E: S. Privacy: None. Confidence: Verified (exists), Unverified (format).

**D5. "Which entry am I cheaper at" using CRZ entry detection groups**
- t6yz-b64h gives entries per detection group per 10 minutes (verified), a free way to say which entry is busy, e.g. Brooklyn Bridge vs Carey Tunnel. Use as a congestion prior only. E: M. Privacy: None. Confidence: Verified.

**D6. Highway personality packs (FDR, BQE, Cross Bronx, Major Deegan, Harlem River Drive)**
- Feel: a New Yorker knows these roads have rules and moods: FDR and Henry Hudson Parkway north of 59th ban commercial vehicles (verified list); Harlem River Drive is passenger-only in its parkway sections (Unverified); Major Deegan has the Bronx truck exit patterns; Cross Bronx has Alexander Hamilton Bridge approaches and constant queuing near the GWB; BQE is the truck route.
- Hook: router extraCost + blocked callback; per-road "advice" strings in nav_strings.dart.
- Data: parkway ban from DOT page (verified), truck routes jjja-shxy (verified), speed factors from i4gi-tjb9 (in use). Personality notes are hand-written text; mark as editorial, not data.
- E: M. Privacy: None. Confidence: Verified for bans, Unverified for HRD.

**D7. Verrazzano/BQE jam alternate planner**
- Feel: when the Verrazzano or the BQE is jammed, people reach for Gowanus/Prospect Expy/Belt or Bayonne/Goethals. The router can already compare. The missing piece is knowing it is jammed.
- Data: i4gi-tjb9 includes Staten Island and Brooklyn link ids (the sample row I fetched is a Staten Island link), so a live speed check on specific links is possible with no key. Link coverage is arterial/highway only. Show "speed on Verrazzano/BQE links is X% of normal"; refuse a minute estimate beyond the data.
- E: M. Privacy: None. Confidence: Verified (feed live), Unverified (named-link coverage).

### E. Hazards without tracking, incidents

**E1. Anonymous block-face hazard board (k>=5)**
- Feel: Waze's best feature is "cop ahead / crash / stopped vehicle / blocked bus lane" from other drivers. Waze needs identity and location trails.
- Design: report taps pinned to a block face (not a GPS trace), reporter id rotates daily, time rounded to hour, no storage on the phone of a trail; a hazard is published only when >= 5 distinct reporters agree (matches Masterfile 33's pipeline; Masterfile already has five report kinds, none a traffic hazard). Never include "police presence" reports as a first kind: legal risk and abuse; start with "blocked lane / blocked hydrant / double-parked truck / flooded street / pothole".
- Hook: backend /v1/reports (kinds), report_guard.py, mobile reports UI.
- Data: crowd; NEEDS HOST (no backend is hosted). Offline form: local-only "report to 311" hand-off. 
- E: L. Privacy: Med (small-k cells in thin areas leak; keep k and hour-rounding; do not publish areas with fewer than 5 users). Confidence: n/a (design), Likely it will have thin coverage at launch: say so in the UI.

**E2. Official-incident overlay from free feeds only**
- Free options: NYC street closures (in use), events tvpp-9vvx (verified), Open Streets uiay-nctu (verified, with hours), weekly traffic advisories page (HTML only, no feed per DOT page), DOT camera feed (gated). 511NY has an events API but needs a free key: flag as gated, optional.
- Hook: live_feeds.dart (closures and weather already there), router blocked/extraCost.
- E: M. Privacy: None. Confidence: Verified (datasets), Verified (advisories have no feed).

**E3. Flooded-street and rain behavior**
- Feel: Bronx drivers know which dips flood (Bruckner/Hunts Point, Major Deegan near Yankee Stadium on heavy rain, Hutchinson near Pelham Bay). 
- Data: NYC Stormwater Flood Maps exist on NYC OD (not re-fetched: Unverified ID). Weather multiplier in conditions.dart is a placeholder per Masterfile 35. Use flood-map polygons to add penalty only when NWS says heavy rain. Hook: conditions.dart WeatherKind.heavyRain.
- E: M. Privacy: None. Confidence: Unverified.

### F. Parking supply: permits, meters, garages, tow, residential

**F1. Be honest about residential parking permits**
- NYC has no neighborhood residential permit system like other cities; "permits" are agency, placard, and school permits (parkingpermits.nyc.gov, annual XLSX report on DOT data feeds page). The app should not suggest it can find "permit parking". Hook: nothing to build; a UI clarity point. Placard (PPPD) never relaxes hydrant, bus stop, No Standing (Masterfile 27.2).
- E: S (copy). Privacy: None. Confidence: Likely.

**F2. ParkNYC/meter "pay ahead" and 'reduced time' reminders**
- Hook: pay-ahead meter math exists. Add: "meter ends 7 pm; you are legal to park free after; alarm 10 min before next restriction". Data: e7yp-wx55 block faces, 693u-uax6. E: S. Privacy: None. Confidence: Verified (datasets).

**F3. Park Smart note: unverified**
- Park Smart is a historic DOT pilot (Park Slope/UES, sources are old news items); I could not confirm any active Bronx program. Do not build. Confidence: Unverified.

**F4. Garage and lot fallback with capacity, no prices**
- Feel: when the street fails, a driver wants "licensed garage, 120 cars, 3 blocks" now.
- Hook: destination_ranker as a "last resort" candidate; car screen list; the existing "garage fallback" deep links (Masterfile A_B P9/P10 mention garage fallback).
- Data: DCWP Issued Licenses w7w3-xahh, category "Garage & Parking Lot" (Bronx rows have lat/lon and vehicle capacity: verified). Rates and open hours are NOT in the data: say "call or see sign". Also the DOT municipal facilities list (page exists; not parsed).
- E: S. Privacy: None. Confidence: Verified.

**F5. Tow flow: "my car is gone" in 3 taps**
- Feel: panic. Real flow: check posted-sign tow cause, then DOF/NYPD lookup, then the correct pound and hours.
- Hook: existing boot/tow shield in ocr and vault; map "locked car".
- Constraint: the official lookup is plate-based; the app must hand off to the DOF/NYPD page, never store or query plate data in backend; do not use qmh3-uvgq (Scofftow) or nc67-uf89.
- Data: pound addresses verified: Bronx 2444 Exterior St (hours verified above). Manhattan and Staten Island pounds are not on that NYPD page: Unverified. Use the NYPD page as the source, not memory. Add "pounds are closed on the six major holidays" (verified) and a "bring ID and registration" reminder only after reading the fee page (Unverified).
- E: S. Privacy: Low (no plate leaves device). Confidence: Verified for Bronx pound.

**F6. "Where did I leave it" reverse lookup for ASP movers**
- Already largely exists (locked car, Bluetooth auto-pin). Skip. 

### G. Trucks, routes, clearances

**G1. Truck-route-aware routing (not only height)**
- Feel: the single biggest ticket for a box truck is "off truck route" and low-clearance strikes.
- Hook: router.blocked/extraCost, vehicle_profile.dart (today only heightFt enforced), road_graph LION segment ids.
- Data: jjja-shxy truck routes (verified, LION segmentid key, Through vs Local); routing rule: prefer Through then Local; leaving the network only for the last stretch to the destination (local delivery exception). Weight/width limits are free text in `restrictio`: parse a few, show the rest as text. Overnight truck parking pilot at Hunts Point listed by DOT.
- E: M. Privacy: None. Confidence: Verified.

**G2. Bridge-strike hotspot warning**
- Feel: "this is where trucks hit the overpass".
- Data: jdn9-td9w (verified; Bronx 252 rows; includes struck_overpass, truck_route flag). Hook: clearance.dart as a third kind `strike` that adds a warning even where the NBI height is missing. 
- E: S. Privacy: None. Confidence: Verified.

**G3. Parkway commercial ban in routing for vans/pickups**
- The app flags parkway bans for parking; the router should block these for a truck profile and warn for a "commercial plate/lettering" van. DOT does not define "commercial" on the page; show "if your vehicle is commercial". 
- Hook: vehicle_profile + router.blocked. Data: DOT parkway list (verified) + name matching to segments. E: S. Privacy: None. Confidence: Verified for list, Unverified for van definition.

**G4. Weight-limit awareness via Weigh-in-Motion data**
- 4fwc-j3vn exists (updated 2026-11-25), contents not inspected. Could show where scales are; low value for drivers unless it shows enforcement. Confidence: Unverified usefulness. Skip unless the owner wants it.

**G5. Hunts Point industrial zone from official boundary**
- Replace hand-drawn rectangles that change a verdict (Masterfile 27.1, rule_evaluator.dart:320). Source: NYC Industrial Business Zones boundary (Unverified ID; the app must not guess). E: S once source found. Privacy: None.

### H. Weather, snow, emergencies

**H1. Snow-emergency route behavior done honestly**
- Feel: snow days: priority streets plowed first, cars parked there may be moved.
- Data: DSNY Snow Priority sh4i-rsb8 (verified, but dataset updated 2024-02-06: stale; label "city data dated Feb 2024"). The legal "snow emergency route / no parking" details and plow letter meanings are not confirmed (the Masterfile NAV ladder says so).
- Hook: conditions.dart snow-plow priority (already there); parking: warn "this is a plowed-first street, do not leave the car in a snow emergency".
- E: S. Privacy: None. Confidence: Verified (data), Unverified (rule text).

**H2. Hurricane evacuation zone awareness**
- Data: epne-qv9x zones (updated 2026-11-02, verified listing). For a driver: "this garage is in Zone 2". Rare use; low priority. E: S. Confidence: Verified.

### I. Events, closures, film shoots, UN week, marathon

**I1. Event/parade/street-fair "No parking, tow-away" overlay for today and tomorrow**
- Feel: Puerto Rican Day, Dominican Day, Bronx Pride, Yankees home games, marathon, UN General Assembly week: drivers learn by tow.
- Hook: map layer + rule_evaluator as an advisory finding (never overrides a sign); notify the night before for a locked car.
- Data: tvpp-9vvx (verified fields incl. street_closure_type, borough, times); Open Streets uiay-nctu (hours). Caveat from Masterfile 27.2: film shows only when it affects streets 5+ days; events data is permits, not enforcement; sign on the block rules.
- E: M. Privacy: None. Confidence: Verified.

**I2. Film-shoot "temporary No Parking" guard**
- Feel: the orange paper signs the night before; drivers get towed anyway.
- Data: tg4x-b46p (verified listing, updated 2026-12-01): fields not inspected (Unverified); film vehicles can park within 5 blocks even in No Standing (Masterfile 27.2).
- Pair with the OCR sign scanner (core/ocr) to read a photographed temporary sign. Hook: ocr/parsers + the "sign_missing" report path.
- E: M. Privacy: Low. Confidence: Verified (dataset), Unverified (fields).

**I3. Stadium day mode that works offline**
- Masterfile 27.3 item 10 already says: make Yankee Stadium logic work from a cached schedule. Add garage list near the Stadium from DCWP (F4) and the 161st/River Ave walk to the 4/B/D. Source for schedule: MLB public schedule (not verified here; Unverified).
- E: M. Privacy: None.

**I4. Pre-trip "streets closed on your route" at departure time, not creation time**
- live_feeds.dart caches closures for 30 minutes; add a re-check at start and at each reroute; show "2 closures avoided". Data: i6b5-j7bu (in use). E: S. Privacy: None. Confidence: Verified.

### J. One-way, grid logic, driving behavior

**J1. "Grid shortcut" and bad-turn cost tuning**
- Feel: NYC cutting-through logic (avenue vs cross street, left turns across traffic cost minutes, right turn wins on busy avenues). TurnCosts exists with "first guesses until field tests". 
- Hook: router.dart TurnCosts per road class and hour. No data source: needs field test. Confidence: n/a.
- E: M. Privacy: None.

**J2. "Park once" circle-the-block estimator**
- Feel: how long will I circle? spot_likelihood.dart exists; feed it block-face supply from signs/meter faces and the time of day. Already in code; improve presentation: "Typically 12 minutes to find a spot near here Thursday 7 pm" is NOT possible without real data: say "estimate from rules, not from other drivers".
- E: M. Privacy: Low. Confidence: Likely.

**J3. Double-lane and "stuck behind a double-parker" bus lane note**
- No data source; skip. (Included as a gap, below.)

### K. Gas, EV charging

**K1. EV charger finder, minimal**
- Data: bpkx-gmh7 (verified fields: station, address, lat/lon, fuel type, access hours, public/private group). Public chargers only. Availability (is a plug free right now) is NOT in the data; networks need keys. For city-owned chargers, the municipal dataset has sessions only (and personal columns, avoid).
- Hook: destination_ranker candidate "Charge here" (EV profile) + car screen list.
- E: S-M. Privacy: None. Confidence: Verified for locations; Unverified for connector types per station beyond what the row shows.

**K2. Gas: say no, honestly**
- There is no free ungated per-station price feed. EIA weekly NY averages need a free key (gated by registration). OSM station locations carry the share-alike licence question in Masterfile. Recommendation: do not build a gas feature; offer a "nearest gas station" search only if the owner approves OSM. Confidence: Unverified (EIA terms not fetched).

### L. Safety / accessibility drivers care about

**L1. Voice-first arrival rule readout**
- "Park here" prompt reads the verdict aloud for a driver who cannot look: "Legal until 4 pm today; hydrant 12 ft ahead". Hook: core/voice, nav_strings. E: S. Privacy: None. Confidence: Likely.

**L2. Android Auto driving-safe surfaces**
- Masterfile NAV ladder: Android Auto NAVIGATION needs a Play review; PARKING surface exists. Keep parking-only, defer nav screens until a device-tested build exists. E: L. Privacy: None.

---------------------------------------------------------------------
## 4. Honest gaps (do not promise these)

1. Individual school-zone speed camera locations: DOT publishes none (verified FAQ). Any "camera ahead" pin would be invented.
2. Turn restrictions, lane arrows, signal timing: no free city dataset (NAV ladder); calming points only.
3. Live DOT cameras and 511NY events: gated (agreement / key). Not "free ungated".
4. Real-time crossing wait times for MTA bridges: no ungated live feed found; only hourly historical counts.
5. Garage and lot prices and live availability: not in any open data found.
6. Gas prices: no ungated per-station source.
7. Emergency ASP suspensions as a machine feed: none on DOT page; the 311 API needs a key.
8. Left turn on red in NYC: not confirmed by the one official page found (it covers right turn only).
9. Exact bus-stop no-standing length in feet: unconfirmed (Masterfile 27.6).
10. Snow priority data is stale (Feb 2024) and the plow letter meanings are unconfirmed.
11. Anonymous hazard crowd data needs a hosted backend and a user base; it will be thin at launch.
12. School zone DOE layers (cmjf-yawu, t26j-jbq7, ruu9-egea) are catchment zones, not safety zones: do not use.
13. NYC OD kj7g-u4gp contains per-session driver identifiers: avoid.

---------------------------------------------------------------------
## 5. Ranked top 15 (value to a working NYC driver x certainty x effort)

| # | Idea | Why it ranks here | E | Privacy | Confidence |
|---|---|---|---|---|---|
| 1 | G1 Truck-route-aware routing (jjja-shxy) | Biggest fine and safety driver for trucks; data verified; hooks into existing router blocked/extraCost and vehicle_profile | M | None | Verified |
| 2 | A1 + A2 ASP morning card, move-by alarm, weather-linked suspension caution | Daily habit for every NYC car owner; calendar bundled through 2027; honest about emergency gaps | S | None | Verified/Likely |
| 3 | B4 Real ACE and bus-lane layer | Largest camera-ticket source for for-hire/delivery; app list is incomplete (4 of 19 Bronx routes) | M | None | Verified |
| 4 | D1 Free-bridge-first crossing chooser | The Bronx-Manhattan decision every day; reuses toll logic | S | None | Likely |
| 5 | I1 Events, parade, Open Streets "no parking" overlay | Tow-day prevention; verified datasets with hours | M | None | Verified |
| 6 | F4 Garage fallback with capacity (DCWP) | Turns "no spot" into an answer; verified data | S | None | Verified |
| 7 | C1 Real posted-limit speed layer (VZV) | Everyone watches the speed limit; real 20/15 values exist | S | None | Verified |
| 8 | D3 + D4 Congestion toll card and official geofence | Money shown to the driver must be right; replaces a fitted line | S | None | Likely/Verified |
| 9 | G2 + G3 Bridge-strike hotspots and parkway ban in routing | Cheap safety for trucks and vans | S | None | Verified |
| 10 | A3 "Moving the car" planner (no double-park blessing) | Most New York habit; useful if it stays legally honest | M | None | Likely |
| 11 | F5 Tow flow with correct Bronx pound and hours | Panic moment; verified address; no plate leaves phone | S | Low | Verified |
| 12 | D2 Per-crossing typical-load prior (ebfx-2m7v) | Free data that finally models crossing choice | M | None | Verified/Unverified |
| 13 | B1/B2 Commercial loading finder and clock | Core delivery need; rule parser exists | M | None | Likely |
| 14 | E1 Anonymous block-face hazard board (k>=5) | The Waze-like feature, privacy-safe; blocked on hosting and critical mass | L | Med | n/a |
| 15 | K1 EV charger finder (bpkx-gmh7) | Growing for-hire use; verified locations; no live availability | S-M | None | Verified |

Near misses: B3 hydrant ruler (S, high value but already partly there; pull into any build for free), I4 closure re-check at departure, D7 Verrazzano/BQE jam check (needs link mapping), C2 school-zone notice (wording only until a safe geometry exists).

## 6. Things to fix or note for the main session (found while auditing)
- Masterfile's tow/pound guidance should use the NYPD page: Bronx pound is 2444 Exterior Street, 10468 (verified 2026-12-02; do not hard-code an address from memory). Manhattan and Staten Island pounds are not on that page.
- Masterfile 27.6 "does the Hunts Point truck pilot still run": the DOT parktruck page still lists it (Hunts Point, Flatlands/Fairfield, Maspeth, ParkNYC 8-hour blocks).
- Add to hard-block list: kj7g-u4gp (driver ids in EV session data), in addition to nc67-uf89 and qmh3-uvgq.
- The ASP calendar bundled covers 2026-01-01 to 2027-12-31 (91 entries), so the calendar is not the near-term risk; emergency suspensions are.
- Right turn on red: 311 confirms illegal except signed Staten Island intersections. Do not state a left-on-red rule until a legal source is read.
