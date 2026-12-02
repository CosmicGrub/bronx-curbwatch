# Bronx CurbWatch: ideas from a New Yorker's daily life (read-only audit)

Auditor lens: renters in walk-ups, delivery workers, night-shift nurses, rideshare drivers, stroller parents, seniors, immigrants in Queens and the Bronx, disabled riders, car-share users, street-parkers.
Date: 2026-12-02. Repo state read: Masterfile 0.11.0, `docs/PRIVACY_POLICY.md` (0.12.x notes), `mobile/lib/features/*`, `mobile/lib/core/*`, `app_en.arb` (442 keys), `settings_registry.dart`, `core/l10n/curb_locales.dart`, `tools/i18n/LANGUAGES.md`, `research/DATA_PIPELINE_REVIEW.md`. No repo file edited. Nothing was run on a device (the Masterfile says none ever has).
Effort: S = under 2 days, M = about a week, L = multi-week. Risk = harm if wrong. Confidence = that the idea fits real NYC behaviour and the repo can host it.

Sections: 0 Critical findings first, 1 What already fits, 2 Ideas (A to N), 3 Languages, 4 Ranked top 15, 5 Do not build, 6 Open questions and memory notes.

---------------------------------------------------------------------------------------------------

## 0. Critical pass (read this first; these outrank any new feature)

### C1. The shipped app reads `nc67-uf89`, a banned dataset (BLOCKER for the brief)
- Evidence: `mobile/lib/core/sync/nyc_open_data.dart:114-125` `lookupPlate()` builds `/resource/nc67-uf89.json?$where=plate='X' AND state='Y'`. `tools/data/secure_data.py:54` lists `BANNED_IDS = {nc67-uf89, qmh3-uvgq}`, and `research/DATA_PIPELINE_REVIEW.md` shows the data pipeline got a guard, but the phone code path has none. `test/log_privacy_test.dart` even builds that URL as its fixture. `plate_watch.dart`, `vault/receipt_vault_screen.dart` ("check plate") and the CHANGELOG 0.5.0 entry all depend on it.
- Why it matters: the owner's brief says the app must not use these two. Also D12 already calls `nc67-uf89` unrepresentative. The live plate lookup is the most privacy-sensitive call in the app (plate leaves the phone, to the city, in a URL).
- Fix options (pick with the owner, do not guess): (a) remove plate lookup and plate watch from the app, keep "open the city's own Pay or Dispute page" with the plate copied to clipboard only on tap; (b) find a different, allowed, per-plate source (none is known; the city's own portal is the sanctioned route). Add a Dart test that greps `lib/` for the banned ids, mirroring `secure_data.assert_not_banned`.
- Dependent claims to correct: privacy policy row "NYC Open Data: your plate and state" (and the "ticket watch" sentence), Masterfile section 2 "plate lookup", CHANGELOG 0.5.0.
- Effort S for removal plus test, M if replaced by a redirect flow. Risk of leaving as is: high (policy breach, trust claim "the plate never leaves the phone" is false when the lookup is on). Confidence 95 percent that this is a real conflict (the string is in shipping code).

### C2. "Can I park here? Yes / Legal" can be wrong, and the UI cannot say "I do not know"
- `app_en.arb`: `verdictQuestion` "Can I park here?", `verdictAnswerYes` "Yes", `verdictLabelAllowed` "Legal". `rule_evaluator.dart` returns `Verdict.allowed` whenever no finding is raised (line ~597).
- Known gaps behind a green "Legal": L9 (about 8,400 signs "other" or info, 469 `verify_on_sign`), L39 (the `sign_notices` table and "verify on the sign" UI are in code only, not in the seed pack), A12 per-block "some signs here not understood" is NOT built, L10 and L46 (side of street often unknown; `bearing_deg` NULL for 8,438 of 12,104 segments), and the pack is a 2026-11-30 snapshot with no in-app data-age badge (A11).
- Result: a block with zero parsed rules, a block whose sign was never imported, a block on the wrong side of the street, and a block that is truly open all produce the same big "Yes".
- Fix (S to M): add a fourth state, "Not sure: read the sign" (amber, never green) when any of: unparsed or `verify_on_sign` count > 0 on the segment, side unconfirmed and the two sides differ, rule count is 0 for a street the pack knows has signs nearby, pack older than 60 days (`kPackOldDays` exists), or alerts not fresh. Rename "Legal" to "No restriction found in our data". Always print "Pack: 2026-11-30" under the hero (the helpers `packAgeDays` and `stampLocal` already exist in `data_freshness.dart`). Confidence 90 percent.
- This is the single most valuable change for a user who parks nightly: a false green costs a $65 to $115 ticket or a tow; a true amber costs ten seconds.

### C3. Construction permits become a hard "No Stopping, vehicles may be towed" for the whole segment, around the clock
- `rule_evaluator.dart:515-535`: any permit with `start <= now < end` yields `FindingSeverity.hard`, `RuleCategory.noStopping`, text `ruleConstructionNowDetail` = "{purpose} until {end}. Vehicles may be towed."
- `ConstructionPermit` (`curb_models.dart:207`) holds only `segmentId`, `start`, `end`, `purpose`. It has no side, no hours of day, no "sign posted" flag, and a DOB or DOT permit that runs six months is not a six-month tow zone; real No Stopping needs posted signs and often only works certain hours. So (1) false red on a block people can really park on (users stop trusting the app, or park illegally elsewhere because red appeared everywhere), and (2) for a real work zone the sign text is the authority and the app is not showing it.
- Fix (S): demote permit findings to soft ("Street work permit on this block until {end}. Look for posted No Stopping signs"), never category `noStopping` and never "may be towed" unless a sign-derived rule backs it. Keep a hard result only when a closure dataset row names the curb lane AND the hour. Also drop permit-driven "move by" alarms unless the time window is known (`alarmPermitNightTitle` family). Confidence 85 percent.
- Same logic for stadium lockout (hard) and hydrant mask (hard from a computed 15 ft): keep those hard but label stadium as "per city lockout schedule" and hydrant as "within 15 ft of a mapped hydrant (map data can be off)".

### C4. Stale data shown as fresh
- Good: `AlertsStatus` and the banner keys `alertsStaleBanner/NeverBanner/CheckingBanner` exist, `kAlertsMaxAge` = 3 h, and `FreshnessGuard` exists. But: L4 no backend is hosted, so every user is permanently `neverChecked` for emergency ASP suspensions, snow and flood alerts; L31 and L38 the signature and expiry check are inert until a key is pinned.
- Consequence for a New Yorker: on a day the city suspends ASP for a surprise reason (snow, a religious observance not in the bundled .ics, an emergency) the app says "Move by 8:30" and the person ends up moving the car for nothing, or the reverse: the app says "ASP suspended" from a cached document when it is not (guarded by `valid_until`, only once signing exists).
- The bundled ASP calendar (`asp_calendar_data.dart`) runs 2026-01-01 to 2027-12-31 and its comment says religious suspensions "arrive through the server calendar": with no server, those never arrive. Make the empty state explicit in the hero: "Today's city suspension notice: not checked" with a one-tap "Check NYC ASP page" deep link (nyc.gov/311 ASP page), instead of silent default.
- Fix (S): pin the hero chip to the freshness model: "Alerts checked 2:05 PM" or "Alerts not checked; ASP may be suspended today, check 311". Confidence 90 percent.

### C5. Wrong-side and wrong-curb risk is invisible to the user
- L10 LinkNYC has no BSSIDs, the side-of-street guess uses GPS plus the driving heading (0.9.3), `side_inference.dart`. A Bronx block has an even and an odd side with different ASP days. A wrong side means a wrong ASP day, i.e. a wrong "move by".
- Fix (S): when the side was inferred (not tapped), show both sides side by side on the parked card ("This side: Tue and Fri 9:30 to 11. Other side: Mon and Thu 11:30 to 1") and require one confirm tap before a move-by alarm is armed. The alarm text already includes the street (`hasStreet` select); add the side words (`sideNorth` etc. already in ARB). Confidence 85 percent.

### C6. Tone and wording that overpromise
- "Legal" label, "Yes", "Safe" vibes: replace with "No restriction found" and "Restriction found". "Vehicles may be towed" without evidence (C3). Hero never prints a confidence or a data date.
- `ruleStreetCleaningDetail` and `citeSweeperMyth` ("Posted ASP rules apply for the full window, even if the sweeper already passed") are correct and valuable; keep. 
- 311 hand-off is a page link, not a form (D14); make sure copy never says "report sent". Statute citations, fines and DOF clocks are unverified (L11): tone "Ticket due in 30 days" must say "per the ticket" and not state a law. Confidence 85 percent.

### C7. Machine-translated safety text (L40)
- Badges `badgeDictionaryChecked`, `badgePreview`, `badgePreviewCaution` and the `englishGovernsNote` already exist. Good. Risk: a wrong Haitian Creole or Bengali "No Stopping" is worse than English. Fix: for any language with badge `preview`, always show the rule line plus the original posted-sign English quote beneath it (the `{raw}` quote already exists in `ruleStreetCleaningDetail`). Pictograms for the five major categories (no stopping, no standing, no parking, metered, ASP) so a rule is legible even if the words are not. Confidence 80 percent.

### C8. Smaller confusions to fix
- Seven missions (`missionPark/Load/DropOff/SpotSniper`) are jargon: "Spot sniper" means nothing to a nurse at 7 AM. Rename in ARB to plain: "Leave it here", "Loading (2 h)", "Quick drop-off (15 min)", "Find a spot for tonight".
- Lock sheet (`profile_lock_sheet.dart`) asks for vehicle details first; a first-time user must understand why before they type a plate (see idea K1).
- Many controls (16 in the tour): too many for a first session. Keep the tour, but make the default home 3 buttons (see idea L2).
- Permissions: Wi-Fi RTT, Bluetooth, activity recognition, "nearby Wi-Fi devices" are asked in a bundle in the policy text; stage them (ask at the moment a feature is first turned on, which the opt-in settings already imply).

---------------------------------------------------------------------------------------------------

## 1. What already fits the city (keep, do not rebuild)

| Existing | Why a New Yorker will care | Where |
|---|---|---|
| ASP calendar offline, "move by" alarms (evening, 60 min, 15 min, now, day-6 vehicle guard) | The twice-a-week move is the core ritual | `core/notifications/alarm_scheduler.dart`, ARB `alarmMove*`, `alarmDay6*` |
| Spot photo + garage level + "walk back" + "guide me to the car" + "Car not there?" (Bronx pound address, hours, bring list) | The "where did I park" panic, especially in garages and after snow | `features/map/find_car_screen.dart`, `car_missing_screen.dart`, `core/location/tow_pound.dart`, `find_car.dart`, `walk_back.dart` |
| No account, hardware-locked profile, SQLCipher DB, AES photos, export and delete | Trust, shared phones, immigrants wary of apps | `core/privacy/*`, `storage/*` |
| Offline pack, 7-day guard, truck rules (overnight residential 9 PM to 5 AM, IBZ exempt, 3 h commercial) | Delivery and commercial users | `rule_evaluator.dart` |
| Quiet hours for prompts, TTS readout, 1.6x text, 48 dp targets | Night shift, seniors | `core/settings/quiet_hours.dart`, `core/voice/*`, `accessibility_test.dart` |
| Language registry with RTL, TTS tags, badges, Simple English `en-XS` | Citywide languages | `core/l10n/curb_locales.dart` |
| Home widget (`CurbWidgetProvider`, `widget_curb.xml`) | Glance at move-by time | `android/.../CurbWidgetProvider`, `res/xml/curb_widget_info.xml` |
| Vault, 7-point defect audit of tickets, dispute PDF/CSV, hearing reminders | Ticket dispute help | `core/ocr/ticket_defect_auditor.dart`, `features/vault/dispute_exporter.dart` |

---------------------------------------------------------------------------------------------------

## 2. Ideas

Format per idea: **Name** | helps | how | hook | data, privacy, cost | effort | risk | confidence.
Free only. No new third-party hosts without updating the allowed-host audit gate and the privacy policy table.

### A. The ASP dance

**A1. Adaptive "move it" plan (the real ASP dance)**
- Helps: every street-parker (the Bronx majority), especially renters in walk-ups, parents, night workers.
- How: today alarms are per session. Add a repeating "My block" schedule built from the parked block's ASP windows. Each cycle the app (1) checks the bundled calendar for a holiday suspension, (2) checks the freshness model (C4), (3) offers "Skip this time: ASP is suspended Thursday (Eid)", and (4) after the user confirms they moved, re-arms the next window. Missing a confirm tap is fine: the "day-6" guard stays as backstop.
- Adapt to schedule: user sets "my usual car-free hours" (commute, shift) once; the plan proposes the best of the next two legal windows that fit, e.g. "Move at 8:15 AM before you leave, or tonight after 11:30 when ASP ends for Wednesday".
- Hook: `AlarmScheduler` (add a "series" id), `session_controller.dart` (planning), `settings_registry.dart` (new section "My move plan"), new `features/map/move_plan_sheet.dart`.
- Data: bundled `asp_calendar_data.dart` plus the block's rules; all on device. Cost: none.
- Effort M. Risk medium: wrong side or wrong rule means a missed alarm, so tie to C5 side confirm and C2 "not sure" state. Confidence 85 percent.

**A2. "Is ASP on today?" one-line, first screen**
- A top-of-app chip: "ASP: in effect today" / "ASP suspended today (reason)" / "ASP: not checked". Answer in two seconds without a block. Bundled calendar gives the offline answer; freshness model tells if a live notice is missing (C4). 
- Hook: `bronx_map_screen.dart` HUD, `override_state.dart` `aspSuspendedOn`, ARB new keys. Effort S, risk low, confidence 90 percent.

**A3. Alternate-side "swap with a neighbor" reminder, no accounts**
- Many families trade spots with a neighbor on suspension days. A local note "Park on the other side from tonight (Tue)": the app proposes the nearest legal block for today's window, using the existing `destination_ranker.dart`. No sharing needed. Effort S, risk low, confidence 60 percent.

**A4. Quiet, adaptive wording for the night before**
- Evening reminder `alarmMoveEveningBody` ("Set your plan tonight") is vague. Make it specific: "Tomorrow 9:30 to 11 AM no parking on E 170th. Moving it by 9:15 saves you $65." Fine amount hidden unless the user opted into amounts (fines unverified, L11): keep text "ticket" and not a number. Effort S, confidence 80 percent.

### B. "I'm double parked, 10 minutes"

**B1. Double-park timer ("Hazards on")**
- Helps: delivery drivers, parents on drop-off, anyone running in for a minute, rideshare.
- How: one big button on the home screen "Double parked: 10 min". It starts a visible countdown with 3 and 1 minute vibrations, shows "no stopping or no standing at this spot?" using the quick-drop-off mission rules (`Mission.quickDropOff`, 15 min, No Standing exempt), and shows a plain line "Double parking is illegal everywhere in NYC. This timer is a reminder, not a permission." No data collected.
- Wording discipline: never imply that 10 minutes is allowed. The app has no rule for double parking, so the timer is only "return by". Make the first-use dialog say that.
- Hook: `session_controller.dart` (a lightweight session kind), `alarm_scheduler.dart`, widget and lock-screen glance (idea M1). Effort S, risk medium (encouraging illegal behaviour; mitigate with the wording), confidence 65 percent.

**B2. School-pickup and alternate-side drop-off helper**
- Parents: shows the nearest legal "quick drop-off" curb (No Standing exempt, no hydrant, usable length, 15 min) near the destination. Reuses `destination_ranker.dart` plus mission `quickDropOff`. Effort S, confidence 70 percent.

### C. Shift-worker and night-parking modes

**C1. Night mode in the rules view ("tonight until 7 AM")**
- Helps: nurses, transit workers, bartenders, security.
- How: a mission-like preset "Tonight": horizon from now to a user-set return time (default 8 AM), sorted by the earliest restriction after return. Includes truck overnight ban for commercial plates. Already `Mission.spotSniper` is 8 h; rename and parametrize with a return time. Show "Leave by" line ("leave-by" already added in 0.10.0).
- Add quiet-hours fix: L42 notes a non-urgent alarm deferred by quiet hours can land after the move-by time; a night-shift user would be hit. Make move-by alarms ignore quiet hours when the restriction starts within 2 hours (or give a "Never silence move-by" switch).
- Hook: `quiet_hours.dart`, `settings_registry.dart`, `arrival_plan.dart`. Effort S to M, risk low, confidence 85 percent.

**C2. "Safe to walk to the car" light note**
- Night workers: the "walk back" screen can show a short "share my walk" (system share sheet only, no accounts, no tracking) and well-lit major route preference, no data. Do NOT claim safety (see Do not build). Effort S only for the share-sheet link, confidence 50 percent.

**C3. Overnight arrival: "where tonight" ranking weighted by time**
- `destination_ranker.dart` already ranks by arrival time and walk time; add an "arrive at 1 AM" input and prefer blocks whose first restriction is after 8 AM and which are near transit stops with late service (transit pack exists, `core/transit`). Effort S.

### D. Delivery and commercial loading mode

**D1. Loading mode with commercial-zone awareness**
- Helps: delivery workers, contractors, movers, florists.
- How: `Mission.activeLoading` (2 h) exists. Add a "Commercial" profile preset (vehicle class `commercial`/`van`, plate type COM or a "I have commercial plates" toggle) that: lists the nearest "Commercial Loading Only" and meter-with-commercial-rate curbs, shows the 3 hour commercial cap with a countdown, and the commercial overnight residential ban (9 PM to 5 AM, IBZ exempt, already in the engine).
- Hook: `vehicle_profile.dart`, `profile_lock_sheet.dart`, `nearby_list_sheet.dart`, `rule_evaluator.dart` unchanged. Effort M, risk medium (commercial rules vary: Midtown Commercial Parking, METER commercial rates are not in the data), confidence 65 percent.
- Honest limit: Commercial Metered Parking Program discount and the NYC Stipulated Fine program are not modeled; do not imply them.

**D2. Stop-by-stop "I'll be here N minutes" route list**
- A multi-stop day: enter 3 addresses; the app ranks each stop's best curb and reuses geosearch (`core/sync/geosearch.dart`, no key). Hand-off to maps for driving. Effort M, risk low, confidence 40 percent (nice, but a routing app already exists); keep as a backlog item.

### E. Visiting-friend "where can I park near this address tonight"

**E1. Address to arrival plan ("Visiting: 3 hours / overnight / tomorrow")**
- Helps: anyone visiting, family on a weekend, dinner out.
- How: R5 destination search exists (`geosearch.dart`, `destination_ranker.dart`, `discovery_panel.dart`). Add a "Visiting" entry on the home screen: type or paste an address (or accept a share intent from Messages or Maps: `ACTION_SEND` text), choose "until when", get 3 ranked blocks each with the verdict, the first restriction after the stay, walk time, and a "text this plan to the host" button using the share sheet (plain text only: "Park on Crescent Ave west side until 9 AM Thu. Move by 8:45").
- Why it fits: NYC visitors are told "just find something", and the failure is a ticket. The plan covers the stay length, which no other app prints.
- Privacy: address text goes to NYC Geosearch (already in the policy table). Do not store; clear on close.
- Hook: `discovery_panel.dart`, `destination_ranker.dart`, `core/session/arrival_plan.dart`, Android intent filter for text share. Effort M, risk medium (the plan reads as a promise: tie to C2's "not sure" state and label "estimate"), confidence 85 percent.

**E2. "Friend parks at my place" invite card**
- The host sets "Visitors can park" for their own block (owner's curb knowledge plus the app's rules), generating a plain text or QR card with the rules for the day and a time range. Local file or share sheet only. Effort S, confidence 45 percent.

### F. Weather: "it's raining/snowing, where is safest"

**F1. Weather-aware ranking, with honest data limits**
- Helps: everyone in a nor'easter; people who fear flood-prone blocks (Hunts Point, Throgs Neck, Soundview), people with stroller or wheelchair who avoid long walks.
- How: the app already reads NWS (api.weather.gov, at a fixed borough point) for snow and flood warnings (Masterfile "Other": snow and flood warnings). Add a "Storm" view: (a) during a snow emergency list the city's designated snow routes as "do not park" if a bundled dataset exists (check the DOT snow priority network; I did not verify its availability, mark as to-verify), (b) during flood warnings, show blocks near coastal or low flood-hazard areas (NYC Flood Hazard Mapper is a public layer; to-verify licensing and format) as "water risk", (c) rank safe curbs by walking distance to the destination and shelter (transit pack entrances).
- Be exact: "safest" is a claim the app cannot back. Use "Lower flood-zone exposure" and "Not on a snow priority route".
- Data: NWS (already allowed host), bundled static layers; cost none. Effort M to L, risk high (a wrong "safe" in a flood), confidence 55 percent for the storm view, 80 percent for the snow-route no-park line if the dataset is confirmed.
- Hook: `core/nav/conditions.dart`, `live_feeds.dart`, `override_state.dart`, map layers.

**F2. After-the-storm "dig-out and move" reminder**
- After snow ends the city often changes ASP; show a calm note "ASP rules often resume 24 h after the storm; check 311" without asserting rules (C4 style). Effort S.

### G. Did they tow me, or did I forget where I parked?

**G1. One flow, three questions (extend `car_missing_screen.dart`)**
- Helps: everyone, at their worst moment.
- Today: static Bronx pound info plus official links; plate never leaves the phone; no live lookup (and C1 means do not add one from `nc67-uf89`).
- Add a triage, in order: (1) "Did you save a spot?" opens the saved pin, photo and garage level (already built: `find_car_screen.dart`). (2) "Was there a posted restriction at that spot?" shows the rule that applied at the parked time from the on-device parking record (the 0.9.3 "parking record" in the vault stores what the app read): "At 3:10 PM Tue this block had no parking until 11:30" is the likely reason. (3) "Do you think it was towed?" opens the city's own tow lookup and 311 article with the plate copied to the clipboard on tap (user chooses; never auto), plus the pound address, hours, closed holidays and what to bring (already in `TowPound`).
- Extras: "Other possibilities" card: marshal or sheriff tow, a private tow from a private lot (call 311 anyway), relocated for street work ("Vehicle relocated" does not go to the pound; ask 311). The `notes` list already covers marshal and "may have been stolen".
- Add "Dispute a tow": the tow fee is separate from the ticket; link the official DOF page (`retrieveUri` exists) and keep any claims out.
- Data: parked record on device, TowPound constants (dated 2026-12-01), no plate sent. To avoid staleness show the date `TowPound.verified` on screen (confirm it is shown). Cost none.
- Effort S to M, risk low if clear, confidence 90 percent. Consider extending `TowPound` to the other four borough pounds when the borough packs ship (A8); Manhattan north of 59th Street already notes the Bronx pound.

**G2. "Parked here" auto-evidence for tow disputes**
- Auto-save the spot photo and the sign photo with geotag and time (already built in 0.9.x). Make "Take 2 photos: your car and the nearest sign" a one-tap flow after the park confirm. This is the single best evidence for a wrongful tow or ticket (and fits the owner's wrongful-conviction-adjacent interests). Effort S, risk low, confidence 85 percent.

### H. Ticket dispute help and "is this ticket valid?"

**H1. Ticket validity check from sign data (honest scope)**
- Helps: anyone who got a summons and wonders whether to fight.
- How: the vault has OCR of a ticket and a 7-point defect audit (`ticket_defect_auditor.dart`). Add a "Did the rule apply?" step: from the ticket's date, time, street, house number and violation code, replay `rule_evaluator.dart` on the pack for that block at that time and show "Our data shows: no parking Tue 9:30 to 11. Your ticket says 10:12 AM. Consistent with a valid summons" or "Our data shows no restriction at that time; check the posted sign and your photos".
- Hard limits: a "valid" result is NOT proof of a valid ticket and a "no restriction found" is NOT proof of a bad one (stale pack, mis-parsed sign, wrong side, C2). Say so on screen. Never assert odds (D12).
- Pair it with evidence: the geotagged photos from G2, the meter receipt (R7), the sign photo, filed under the block (0.9.0 feature). Export the dispute PDF with a "what we checked and what we could not check" box. 
- Data: on-device pack; the ticket image and text stay on the phone. Cost none. Effort M, risk medium-high if worded as a verdict, confidence 70 percent.

**H2. "Where and how to dispute" step-by-step**
- Plain steps with deadlines per the ticket (as printed: "30 days"), links to the official Pay or Dispute (online, mail, in person), and the hearing reminders already there (14/3/1-day, `alarmHearingEveTitle`). No payment inside the app. Effort S, confidence 85 percent.

**H3. Plain-language ticket decoder**
- Tap a violation code on a ticket and read its plain meaning in the chosen language (a static table of the 30 most common codes: 21 street cleaning, 14 no standing, 40 fire hydrant, 38 failing to show receipt, 20 no parking, 71 inspection sticker, 46 double parking, etc.). Sources: nyc.gov DOF violation code list; to verify exact wording before shipping (L11). Effort S, confidence 85 percent.

**H4. Do not use hearing-outcome data for odds** (D12 stands; also `nc67-uf89` is now banned).

### I. Shared car, no accounts

**I1. Family handoff by QR ("who has the car, where")**
- Helps: couples, parents with a teen driver, adult children caring for a parent's car, car-share households.
- How: after parking, tap "Share this spot". The app builds a small signed JSON (lat, lng, street, side, move-by, optional photo hash) and shows it as a QR (also as a plain `curbwatch://spot?...` text link through the share sheet). The other phone scans or taps; it opens in the same app and creates a read-only "Shared spot" card with the move-by countdown and Guide-me. Return handoff: they scan back.
- No server, no accounts. The QR payload is ephemeral and only on the two phones. To avoid abuse keep it under 600 bytes, no plate, no name, display "received 2:14 PM".
- Better still: add an "I moved the car" button that sends the update the same way.
- Hook: new `features/map/share_spot_sheet.dart`, `core/session/session_controller.dart`, Android intent filter for the `curbwatch` scheme (to confirm: the app uses Flutter, so use `app_links`-style handling; check the plugin is already in `pubspec` before adding; no paid service), QR via a pure Dart package (check licenses).
- Data: all on device. Effort M, risk low, confidence 80 percent. Do NOT sync history (see Do not build).

**I2. Multiple vehicles on one phone**
- The profile is a hardware-locked singleton (`device_profile_repository.dart`). Households with two cars (or a work van and a personal car) need 2 to 3 profiles with a swap switch. Effort M, risk low, confidence 75 percent. Each plate stays local.

**I3. Car-share (Zipcar, Turo, Getaround) mode**
- Drop the plate requirement: "Borrowed or shared car" with only size and class. The app uses vehicle length for curb fit; plate is only used for plate lookup and plate watch (C1 may remove those). Effort S, confidence 70 percent.

### J. Neighbor signals and community corrections

**J1. "Block is clear" anonymous neighbor signal, k >= 5**
- Helps: street-parkers who time the spot, families trading information, people waiting for the sweeper to pass.
- How: today `core/session/community_reports_service.dart` and the backend support counts-only reports and a departure pulse (`shareDepartures`, default OFF), and the report threshold is 3 with a known Sybil issue (L6). Add a "Block is clear now" (nobody parked there, or the sweeper passed, or spots free) sample that the app publishes only when the user chooses, and that the app shows only when at least 5 distinct installs contributed in the last 30 minutes for the same segment (k >= 5). Below 5, show nothing (not "0 clear"). Round time to 5 minutes, send no precise location (segment id only), no device id beyond the rotating anonymous token.
- Reality check: with k >= 5, this will be empty on almost every block in a small user base. Make that visible in the owner's plan: it works only on high-traffic blocks, only once a backend is hosted (L4), and it needs rate limits per token and a daily cap (the backend has some). 
- Also a strong disclaimer: "Neighbor signals are hints. They never change the rule."
- Effort L (needs hosted backend, abuse tests), risk medium (gaming, privacy through small k, deanonymization on a quiet block), confidence 45 percent. Treat as post-launch, behind a server switch.

**J2. Community-curated sign corrections ("this sign is wrong")**
- R17 `rule_wrong` exists with the flagged feed at 3 reporters, no consumer (L36). Make it real: (1) client: after "Report: the sign says something else" allow attaching the on-device photo's text only (the OCR result), not the image; (2) server: aggregate per segment; (3) a human review queue (owner) with a one-click "apply as override" that writes to `sign_notices`-style overrides in the signed pack; (4) the app shows "Corrected by neighbors, reviewed 2026-12-10" on the rule line. Never apply automatically (L6).
- Hook: `report_311_sheet.dart`, `curb_inspector_sheet.dart`, `community_reports_service.dart`, `backend/api/main.py`. Effort M for the review tooling, risk medium, confidence 65 percent.
- Trust: show "Reviewed by CurbWatch" vs "Neighbor-reported, unreviewed".

**J3. "Sign missing or damaged" with 311 hand-off**
- Already covered by R8 and `report_311_sheet.dart`. Make the photo and the geotag one tap (G2). Effort S.

### K. Onboarding that earns trust

**K1. "What this app never collects" first screen**
- Helps: everyone, especially recent immigrants, people with unresolved tickets, and anyone with a past with police apps.
- How: before the lock sheet, one screen of seven plain lines drawn from `PRIVACY_POLICY.md` (no account, no ads, no analytics, plate and photos on the phone, location only while the app is open on screen, no sharing with law enforcement because nothing leaves the phone, delete everything in one tap). A "See the full list of what is sent, and to whom" link to an in-app table matching the policy table (OpenFreeMap, NYC Open Data, Geosearch, SpotHero or ParkWhiz on tap, CurbWatch server only if configured). 
- Make it verifiable: show the live "Who has your data" panel in Settings > Privacy (hosts called this session, with counts), built from the allowed-host list the audit gate already has. Effort M.
- Caveat to fix first: C1 (plate to NYC Open Data) contradicts "plate never leaves the phone" until removed or gated behind a clear confirm dialog.
- Hook: `profile_lock_sheet.dart`, `map_guide.dart`, `privacy_section.dart`, ARB. Effort S (screen) plus M (live panel), risk low, confidence 90 percent.

**K2. Earn the permission, not demand it**
- Ask location first and only for the map. Ask notifications when the user arms the first alarm, with the exact reason ("so I can buzz you before the sweeper"). Ask Bluetooth and activity only from Settings (already opt-in). Show a "Works without it" line. Effort S.

**K3. 30-second first win**
- Open the app, see one block verdict with the C2 states, set one alarm. Cut the tour from 16 controls to 5 for the first run; the rest in "More". Effort S, confidence 80 percent.

### L. Languages and plain writing

See section 3 for the verified language list. Ideas:

**L1. Plain-language pass on every rule string (reading level grade 6)**
- Sentences under 15 words, active voice, no jargon ("restriction", "mission", "horizon", "grace"). Examples:
  - `alarmMoveNowBody` "{label} starts now. Grace ends {time}." to "No parking starts now. You have until {time} before a ticket."
  - Missions renamed (C8).
  - `ruleDoesntFitDetail`: say "This curb is about X ft. Your car needs Y ft".
- Keep `en-XS` (Simple English) as the base for translation, since a clear source gives better machine translation (idea L4). Hook: ARB plus the existing `tools/i18n/STYLE_GUIDE.md`. Effort M, risk low, confidence 90 percent.

**L2. Three-button home**
- Park here / Find my car / Visiting. The rest behind a "More" sheet. This also helps seniors and screen-reader users (fewer controls to traverse). Effort M, confidence 75 percent.

**L3. Phrases people already know**
- Use NYC words: "alternate side", "street cleaning", "the sweeper", "double parked", "hydrant", "bus stop", "tow pound", "meter", "muni-meter receipt", "ASP". Avoid "restriction", "citation". The ARB already includes "Street cleaning" and "ASP" labels (`ruleStreetCleaningTitle`).

**L4. Human review before any non-English safety text ships**
- The registry has badges. Recruit native readers through the owner's networks (Bronx community boards, libraries, churches, mosques); a review pass of 90 safety strings per language is a one-evening task and should be tracked in `tools/i18n/REVIEW_STATUS.csv` (exists). Effort M (people), risk low, confidence 85 percent.

**L5. Voice readout in the language**
- `ttsTags` per locale exist. Check on-device TTS availability for ht and yi (not testable here, per `LANGUAGES.md`); fall back to English TTS with an on-screen note rather than mispronouncing. Effort S.

### M. Android surfaces: widget, lock-screen glance, Wear OS, Fold

The owner's phone is a Galaxy Z Fold 5. The repo has one home-screen widget (`CurbWidgetProvider`, `curb_widget_info.xml`, `widget_curb.xml`) and no Wear OS module and no fold-aware layout (grep for `DisplayFeature`, `Fold`, `WindowSize` finds only `MediaQuery.sizeOf` in map overlay code).

**M1. Widget upgrade: three sizes, glanceable, accessible**
- 2x1: "Move by 8:30 AM" with a colored dot (green after 2 h, amber under 2 h, red under 30 min) AND a text word (never color alone). 4x2: adds street, side, "Guide me" and "I moved" buttons. A 1x1 "Double parked" timer button (idea B1).
- Re-draw at the deadline using an exact alarm (the 0.7.0 notes say widget deadline fixes are uncompiled: verify). Use the Android 12 and later rounded corners, dynamic color, and `android:targetCellWidth`. Effort M, risk low, confidence 80 percent.

**M2. Lock-screen glance (Android 14+) without leaking the plate**
- Android 14 allows lock-screen widgets only on tablets/Fold with the hub mode, and "Live Updates" for ongoing notifications arrive in Android 16 (verify; the repo targets which SDK? check `build.gradle`). Practical route today: an ongoing, silent, public-visibility-off notification "Move by 8:30 AM" using `Notification.Builder` with `VISIBILITY_PRIVATE` and a public version "CurbWatch: reminder active" (R4 already uses private lock-screen visibility). Plus Samsung's Now Bar / Live Notifications on One UI 7 on Fold 5 only if it ships the update (verify before promising).
- Effort M, risk medium (notification permission denied, battery restrictions, L33), confidence 65 percent.

**M3. Wear OS companion (small)**
- A glance tile showing "Move by 8:30 AM, E 170th" and one button "I moved". Standalone data sync via the Wearable Data Layer from the phone app (free, no server). Do NOT put the verdict on the watch ("Yes") without the C2 states. Effort L (a separate Gradle module, Compose for Wear, never built here), risk medium, confidence 40 percent. Put it after the Fold work.

**M4. Fold-aware layout (owner's own device)**
- Add a `WindowSizeClass` and `DisplayFeature` aware layout: on the unfolded 7.6 inch inner screen, a two-pane (map left, curb inspector and rule list right); in flex mode (half-folded), map on top and controls on the lower half (Flex mode, like a laptop). The `map_overlay_layout.dart` already centralizes overlay layout, so extend there. Test with `flutter test` goldens at 884x1812 inner and 904x2316 cover (Fold5 cover is about 904 x 2316 px; verify), plus the emulator "Z Fold" profile.
- Also check hinge avoidance and continuity on fold/unfold (the session state must survive the activity recreation: `configChanges` includes `screenSize|smallestScreenSize|screenLayout`).
- Effort M, risk low, confidence 80 percent (and fits "owner's phone is a Fold 5").

**M5. Quick Settings tile and app shortcuts**
- Long-press icon shortcuts: "Park here", "Find my car", "Double parked 10 min". A Quick Settings tile "Park here now". All static XML or `TileService`; free; works offline. Effort S, confidence 85 percent.

**M6. Android Auto**
- Already PARKING category (Car App Library 1.7.0). Make sure the car screen mirrors the C2 "not sure" state and never shows only "Yes". Effort S.

### N. Seniors, screen readers, offline, donations, tone

**N1. Senior mode (one switch)**
- Text scale 1.6x exists; add "Senior mode": large buttons, three-button home (L2), no map gestures (the map pinch and tilt are hard), plain-language strings (L1), voice readout on by default (`core/voice`), loud alarm tone, confirm every destructive action. Auto-suggest at first run if the system font scale is above 1.3. Effort M, risk low, confidence 80 percent.

**N2. Screen-reader mode (TalkBack) as a first-class path**
- A map is poor for TalkBack; provide a "List view" of the nearest curbs with the verdict sentence per row (`nearby_list_sheet.dart` exists) and make it the default when TalkBack is on. Announce changes with `SemanticsService.announce` (0.10.0 already announces guidance). Hero card: one single sentence read in order: answer, why, until, data date. TalkBack has never been run (A4 notes). Test with the Accessibility Scanner and a real TalkBack pass on the Fold. Effort M, risk low, confidence 85 percent.

**N3. Large print and high-contrast paper card export**
- "Print or text me my rules" in 18 pt: the dispute exporter already makes PDFs; add a one-page "My block, this week" for a person who prefers paper (many seniors tape it to the dash or fridge). Effort S, confidence 60 percent.

**N4. Offline-first honesty in dead zones**
- The pack and calendar are bundled, so verdicts work in a garage or subway-adjacent dead zone. Add: (1) an always-visible tiny chip "Offline: using your phone's data from 2026-11-30" instead of silence, (2) queue reports and pings with a visible outbox ("1 waiting to send") and a "Send now" (CrashLog has a queue; the 0.7.0 notes mention it), (3) the map tiles (OpenFreeMap) are NOT offline: add a "Download Bronx map for offline" (check OpenFreeMap terms and size; vector tiles for the Bronx are a few MB to tens of MB; verify before promising) or a plain "Streets only" fallback drawn from the pack's own geometry so the car pin and the nearest curb still show with no tiles. Effort M, risk low, confidence 75 percent.
- The most useful single thing for subway-adjacent dead zones: save the spot on park confirm without any network (already works since the DB is local) and schedule the alarms locally (already). Keep.

**N5. Optional donations link, no tracking**
- A Settings > About row "Support CurbWatch" opening one external page (the owner's GitHub Sponsors, Ko-fi or Buy Me a Coffee page, to be chosen by the owner) in the system browser. No in-app payment SDK, no Play Billing, no counters, no identifiers; no nag. Check Google Play policy: linking to external donations from an app in the Play Store is restricted unless the app is a registered nonprofit via Play's donation flow; sideloaded APK distribution avoids the issue, but a Play release needs the owner to confirm (verify the current policy text before shipping). Put the link behind the "About" screen only and add the host to the audit gate's allowed-host list and the privacy table ("only when you tap it"). Effort S, risk low (policy), confidence 70 percent.
- The owner's nonprofit plan means this could later point to the nonprofit's page instead.

**N6. Tone: NY-direct, no fluff**
- Style rules for ARB: lead with the answer; one idea per sentence; numbers and times first; no exclamation marks; no "Oops"; no "Sorry!" unless it is the app's fault; say what to do. Examples:
  - Bad: "Uh oh! Looks like parking might be restricted soon."
  - Good: "No parking from 9:30. Move by 9:25."
  - Stale: "Not checked since 2:05 PM. Check the sign."
  - Error: "Couldn't reach the city. Using saved data from Nov 30."
- Keep humor out of safety text; allow one friendly line in empty states only. Effort S, confidence 85 percent.

---------------------------------------------------------------------------------------------------

## 3. Languages: what the City actually serves, and what the app has

Source in the repo: `tools/i18n/LANGUAGES.md` (Team L, 2026-12-01) cites NYC Local Law 30 of 2017 (Admin. Code 23-1101) and Executive Order 120, and ACS 2018 tabulated by NYC City Planning. I did not re-verify these online in this audit (no live web check was run); the figures should be re-read from the primary PDFs before quoting publicly (the document itself flags a transcription anomaly and says rankings are safer than exact counts).

- The ten citywide designated languages per that document: Spanish, Chinese, Russian, Bengali, Haitian Creole, Korean, Arabic, Urdu, French, Polish. (Note: Italian and Yiddish are not on that list; they are Tier 2 in the repo's own plan.)
- The Bronx specifics (ACS 2018 figures from that file): Spanish dominates (about 81 percent of non-English speakers), then Bengali (17,766 speakers at home), French (20,269, mostly West African French), West African languages (43,064, the second largest group in the Bronx, not designated), Arabic (8,891), Haitian Creole (3,265). Implication: for the Bronx, Spanish, French, Bengali, Arabic and West African language support matter more than Chinese; the app's first wave matches the City list, not the Bronx mix.
- What the app has now (registry `curb_locales.dart`): en, en-XS (Simple English), es, zh-Hans, zh-Hant, fr, ru, ko, ar, pl, it (wave 1, badge dictionary-checked); ur, bn (wave 2, badge preview); a wave 3 including ht and yi (no `intl` date data, so they borrow fr and he formats). The Masterfile text (six languages, 308 keys) is out of date relative to the registry: update the Masterfile to say what ships.
- Native review: none (L40). Real gap: about 880 strings were English in the Masterfile count (may have changed); Android Auto and Kotlin text, TTS and many settings strings were English.
- Ideas: (a) ship a language chooser at first run in the user's own scripts (already: `nativeName`); (b) auto-pick from the system locale list (`locales_config.xml` exists); (c) language of the ticket is English only (the app's own research suggests so): the decoder (H3) bridges that; (d) add "Wolof/Yoruba/Twi/Igbo" only via the CBO review route and only after proof of demand; do not machine-ship West African languages unreviewed.
- RTL: Arabic, Urdu, Yiddish need real mirrored layout tests (the registry has an `rtl` flag; check the Fold two-pane layout too).

---------------------------------------------------------------------------------------------------

## 4. Ranked top 15 (value to a New Yorker divided by effort and risk)

Order = do first to last. "Blocker" items go before features.

| # | Item | Why now | Effort | Risk | Conf |
|---|---|---|---|---|---|
| 1 | C1 Remove or replace `nc67-uf89` plate lookup and plate watch; add a banned-id test; fix policy text | Violates the brief; privacy claim false | S | high if skipped | 95 |
| 2 | C2 "Not sure: read the sign" state; rename "Legal"; data date under the hero | A false green is the worst harm | S-M | high if skipped | 90 |
| 3 | C3 Demote permit findings to soft (no 24/7 "may be towed") | False reds destroy trust | S | high if skipped | 85 |
| 4 | C4 + A2 Honest alerts chip and "ASP today" line, with 311 link when unchecked | The core ritual depends on it | S | low | 90 |
| 5 | C5 Show both sides, confirm side before arming the alarm | Wrong side = wrong day | S | low | 85 |
| 6 | A1 Adaptive move plan (repeating ASP series, skip on suspension, fits my hours) | The product's daily value | M | med | 85 |
| 7 | G1 + G2 "Where's my car" triage and two-photo evidence | Panic moment; tow and ticket evidence | S-M | low | 90 |
| 8 | K1 "What we never collect" first screen + live host list | Trust, especially immigrants | S-M | low | 90 |
| 9 | C1 (night) Night mode with return time and move-by alarms exempt from quiet hours | Shift workers; fixes L42 | S-M | low | 85 |
| 10 | E1 Visiting plan: address, duration, 3 blocks, text-the-host share | Common weekly use; no one prints the stay window | M | med | 85 |
| 11 | M4 Fold 5 two-pane + flex mode; M5 shortcuts and QS tile | Owner's device; cheap | M | low | 80 |
| 12 | H1 + H3 Ticket check (replay the rule) and plain code decoder, honest caveats | Dispute help without odds | M | med | 70 |
| 13 | L1 + L4 + C7 Plain-language pass, native review of safety strings, original sign quote under every translated rule | Languages without false certainty | M | low | 85 |
| 14 | I1 QR spot handoff for families | No accounts; fits daily life | M | low | 80 |
| 15 | M1 + N2 Widget upgrade and TalkBack list-first default | Glance and access | M | low | 80 |

Next just outside the top 15: B1 double-park timer (wording care), D1 commercial loading mode, N4 offline chip and streets-only fallback, N1 senior mode, J2 curated corrections (needs hosting), F1 storm view (data to verify), N5 donations link, M2 lock-screen glance, J1 k>=5 neighbor signal (post-launch), M3 Wear OS.

---------------------------------------------------------------------------------------------------

## 5. Do not build (with reasons)

1. Any "safe to park" or "safest in the storm" claim as a flat verdict. The app cannot prove it (C2, F1). Use "no restriction found" and "lower flood exposure".
2. Dismissal odds or "you will probably win" (D12). The only table is unrepresentative; `nc67-uf89` is also banned.
3. Any use of `nc67-uf89` or `qmh3-uvgq`, including via caches, backend ETL, a "plate watch", or an analytic. Add a gate.
4. Live tow lookup that sends the plate to our server. The plate never goes to a CurbWatch server. Even a client-side call to a city API needs the user's explicit tap and the right dataset (C1).
5. Auto-applied crowd corrections to rules (L6). Human review only; never auto-change a verdict.
6. Per-user neighbor tracking, "who parked where", leaderboards, or showing other users' cars. Anonymous counts at k >= 5 only, off by default, and not before there is a hosted backend.
7. Account system, cloud sync of the vault, or "family accounts". The QR handoff covers the need (I1).
8. A "walk home safely" safety score or crime layer (rejected in X2, off-purpose, also unreliable).
9. License-plate reading with the camera of other people's cars; scanning neighbors' plates for "is that car illegal" reports. Harms privacy and invites vigilantism.
10. Live camera feeds and ACE camera "alerts" implying an enforcement location: the transit pack already shows camera routes as "derived and unconfirmed"; keep it as info, no push alerts of "camera ahead".
11. Paid services: Play Billing tips, paid maps, Google Cloud translation, Firebase, analytics, crash SDKs. Everything must stay free and tracker-free.
12. Auto-paying meters or tickets in the app (R7 hand-off only). Payment is the city's and ParkNYC's job (D13).
13. Pushing "ASP suspended, relax" notifications from an unsigned, unfresh feed. A false suspension notice causes tickets. Only post-signing (L31, L38), only with `valid_until`.
14. Telling users a double-parked stop is permitted or "safe for 10 minutes" (B1 is a reminder timer only).
15. Machine-shipped West African languages or Yiddish without native review for safety text.
16. A Wear OS verdict ("Yes") without the C2 states; the watch gets "move by" only.
17. Social features (chat, comments on blocks, ratings of streets). Moderation burden and harassment risk; the 311 hand-off covers complaints.
18. Counting or showing "tickets given on this block today": no real-time source exists; the ticket-risk statistics are historical and must stay labelled so.

---------------------------------------------------------------------------------------------------

## 6. Open questions and notes for the lead

- C1: who decides between removing plate lookup and replacing it with a redirect-only flow? Needs an owner call; the privacy policy and Masterfile must change in the same commit.
- The Masterfile still says six languages and "RTL not shipped"; the registry lists 14 or more including ar, ur, ht, yi. Reconcile the doc with the code (what actually ships in the APK).
- F1 depends on datasets I did not verify (DOT snow priority network, NYC flood hazard layer, their formats and licences); verify before anyone promises a storm view.
- M2 and Live Updates depend on the targetSdk and the One UI version on the Fold 5; I did not check `build.gradle` or the device.
- N5: confirm Google Play's current policy on external donation links before a Play release.
- Language and population figures are from the repo's own research file (ACS 2018 via DCP); I did not re-fetch them. NYC agency language lists (Local Law 30, EO 120) are as cited in that file.
- Memory facts used: the owner's phone (Galaxy Z Fold 5), the no-paid-services preference, "airtight" rigor, and that the owner expects canonical doc updates written directly; nothing new to save from this audit except the C1 finding if confirmed.
- Not done: no device run, no web verification, no build. Everything here is from reading the repo at the working tree on 2026-12-02.
