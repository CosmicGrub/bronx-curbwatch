# Security Council: Detection Engineer review (trust, correctness, false confidence)

Date: 2026-12-03. Scope: `research/IDEAS_BEYOND_THE_BOX.md` against the code in `mobile/`. Defensive review only. Nothing under `mobile/` was edited.

## 0. What was actually run (read this first)

| Item | Status |
|---|---|
| `flutter test test/rule_evaluator_test.dart` (single file) | Run. 23 tests passed. |
| `flutter analyze` | Not run. |
| Any mutation-testing tool | **None was run. No mutation score exists.** No Dart mutation tool is installed (checked `/opt/sdk/pubcache/hosted/pub.dev`: no mutation, property-testing or fuzz package; only `test`, `coverage`, `fake_async`). Every "expected survivor" below is a prediction from reading the tests, not a measurement. |
| Property tests, differential tests | None written, none run. Everything in section 2 is a proposal. |
| Pack statistics | Measured by a read-only SQLite query on `mobile/assets/db/bronx_curbs_seed.db` (pack built 2026-12-01). These are real numbers. |
| Hand-checked claims | Marked "hand-checked, not run". |

Legend per idea: **Verified** = I read the code or data and saw it. **Not verified** = argument only.

## 1. Headline findings (ranked)

1. **The verdict the user sees and the verdict the evidence trail stores can differ.** `VerdictSummary.from` turns `allowed` plus an `Uncertainty` into "Not sure". `ParkRecord.dataFor` (`lib/core/vault/park_record.dart`) stores `verdict.verdict.name` (`allowed`) and the English headline ("OK for the next 24 hours") but never `uncertainty`, `packAgeDays`, alert freshness, mock flag or fix age. The dispute packet and C4 receipts would therefore record confidence the app did not show. Verified.
2. **C10 is mis-described: the mock-location flag is not on parking fixes.** `isMocked` exists only on `NavFix` (navigation distance counting). The parking path (`GpsSource.currentFix`, `PinpointSample`, `FusionMath.fuse`) never carries it, and `rule_evaluator.dart` has no location-trust input at all. Accuracy is used only to size the search radius and the opposite-curb ambiguity test. Verified (grep: `isMocked` appears in two nav files only).
3. **Construction permits already make about two thirds of the map "caution".** In the shipped pack, 82,360 permit rows hit 8,037 of 12,104 segments; at noon on 2026-12-03 **7,915 segments (65.4%)** have an "active" permit, and all 82,360 `purpose` values are null. The engine turns each into a soft finding, so the verdict is `restricted` ("Yes, with limits") with no move-by. B1 would reuse this plumbing. Without a precision gate it adds cry-wolf, which trains people to ignore the one caution that is real. Verified (query plus `rule_evaluator.dart` permit block).
4. **C6 as written contains one untrue property and one vacuous one.** "Shifting the clock by a whole week gives the same verdict" is false in general (holidays, school heuristic, permits, `parkedSince`, pack age, stadium overrides all change with the date). "Every daylight-saving boundary hour" cannot be tested at the evaluator: the engine runs on UTC-flagged wall-clock values and `NycClock` documents that DST edge hours are "approximated as ordinary hours". The one real DST defect (spring-forward makes the 24 h horizon cover 23 real hours, see 2.4) is a false-legal for a one-hour band.
5. **Unknown rule categories become "unrestricted", and that can turn "Not sure" into a confident "Yes".** `RuleCategory.fromDb` falls back to `unrestricted7Day`, which `_binds` never binds. A rule row with a new or misspelt category is non-empty evidence, so `noSignData` stops firing. Verified in code; the current pack has only six known categories, so it is a latent, not active, defect.
6. **Ranking and likelihood overclaim.** `DestinationRanker` puts `allowed` with `Uncertainty` ("Not sure") in the same bucket as confident `allowed`. `SpotLikelihood` weights are self-described "judgement calls, not fitted to data", ignore `Uncertainty`, and use ticket level as a demand proxy (+5 for "light ticket activity"), which sits awkwardly with C11. Verified.

## 2. C6: property tests, mutation testing, differential tests

### 2.1 Verdict on C6: **keep, change scope** (and move it before the new features)

Strongest objection: the existing suite is 23 tests in `rule_evaluator_test.dart` and no test exercises the commercial 3-hour cap, the 7-day guard, stadium lockout, `schoolDaysOnly`, `permitExempt`, holiday suspension through `evaluate`, meters, overnight windows, or any exact boundary (hydrant exactly 15 ft, 21:00 and 05:00, grace at +5:00, pack age 45 vs 46 days). A mutation score on this suite would be low, and a property suite written by the author of the engine shares the author's misreadings of the rules. The oracle must be independent.

Fix: three layers. (1) Independent-oracle differential tests (strongest). (2) Metamorphic/property tests with the true preconditions. (3) Mutation testing to measure whether layers 1 and 2 bite. Gate: engine hard-severity paths must have no unexplained survivors.

Status: Not verified by execution. Code reading verified for every claim below.

### 2.2 Properties (concrete, with generators)

No property-testing package is available, so use `dart:math` `Random(seed)` in plain `flutter_test` tests with 20,000 to 100,000 cases and the seed printed on failure. (Engine speed per call was not measured.) Generators: rules with random category, `daysMask` 1..127, `startMin` 0..1439, `endMin` 1..1440 (including overnight `end<start`, which the pack has: 25 rules), `isPaid`, `schoolDaysOnly`, `permitExempt`; random `now` over 2026-2027 at minute resolution; all four missions; the vehicle classes; random overlays and permits.

| ID | Property | Holds today? | Notes |
|---|---|---|---|
| P1 | **Rule monotonicity.** Adding any rule to a rule set never lowers verdict rank (forbidden > restricted > allowed). | Yes by construction (findings only append; verdict is max severity). | Cheap regression guard for A1/A2 refactors. Hand-checked, not run. |
| P1b | **Uncertainty does not shrink by adding non-binding junk.** A rule with unknown category must raise `unreadableSigns`-style doubt, never count as evidence of signage. | **No** (finding 5). | Fix `fromDb` to return null/unknown and let the loader count it as unreadable. Add pack-contract test P11. |
| P2 | **Horizon monotonicity.** For the same inputs, a longer horizon is never more permissive. | Untestable today (horizon is fixed per mission). | Becomes essential when A1/A2 pass a stay length. Requires the new `stayEnd` parameter (2.4). |
| P3 | **Mission inclusion.** forbidden(quickDropOff) implies forbidden(activeLoading) implies forbidden(parkUnattended); hardness of spotSniper equals parkUnattended; restricted(spotSniper) implies not allowed under parkUnattended. | Hand-checked from `_binds` and horizons: yes. | Not run. |
| P4 | **Calendar shift.** Under stated preconditions (no holiday in `[t-1d, t+8d]`, no `schoolDaysOnly`, no STADIUM overlay, no permits, `parkedSince` and `packBuiltAt` null), evaluating at `t+7d` gives the same verdict, same `moveBy - now`, same grace. Stronger metamorphic form: shift by 1 day and rotate `daysMask`. | Yes under preconditions. | **Do not state it without preconditions.** Without them it is false (finding 4). |
| P5 | **Order and duplicate invariance.** Permuting the rule list, or duplicating a rule, leaves verdict, uncertainty, `moveBy`, governing category unchanged. | Verdict yes. `governing` may differ among ties. | `findings.sort` has no tie-break; Dart's `List.sort` is not guaranteed stable (the likelihood code itself notes this). Fix: tie-break on `startsAt`, then `ruleId`. |
| P6 | **Window oracle.** For random rules and times, `windowsFor` active/next agrees with a naive minute-by-minute scan that re-derives weekday and overnight spill from scratch. Same for `nextAspWindow`. | Unknown. | Independent implementation is the point; keep it under 30 lines. |
| P7 | **Grace law.** No-grace categories (`noStopping`, `noStanding`) never set `graceUntil`; at start+4:59 not forbidden, at start+5:00 forbidden (current code: `now.isBefore(start+5min)`). | Matches code. | Scope of the grace (the code applies it to every category except the two above, including commercial-loading-only) needs a legal check by the owner against the cited rule. Not verified. |
| P8 | **Uncertainty ladder.** forbidden implies `uncertainty == null`; allowed plus any of {side unconfirmed, unreadable>0, no rules and no meter, pack older than 45 days} implies non-null. | Yes. | The reverse gap: **restricted with unreadable signs carries no uncertainty** (it is only computed for `allowed`). Add P8b and decide. |
| P9 | **Entry-point agreement.** For the same segment, time and profile with no pin, `SessionController.refreshNearby` and `evaluateSegment` produce the same verdict and uncertainty. | **No.** `refreshNearby` omits `meter` (so a metered block with no rules shows `noSignData` on the map but not at park time), omits `sideUnconfirmed` and hydrant. | Verified in `session_controller.dart` lines ~560-640. Differential test across the two call sites with a fake DB. |
| P10 | **Mutation of inputs that must not matter.** Locale, phone timezone and phone locale never change the verdict enum, uncertainty, `moveBy`. | Not verified. | The engine imports `CurbL10n` (a `dart:ui` coupling listed in `tools/audit/engine_import_exceptions.txt`). Verdict fields should be locale-free; strings are not. |
| P11 | **Pack contract on the real seed DB.** Every `category` is a known enum value; `days_mask` in 1..127; `start_min` < 1440; `end_min` in 1..1440; `end_min != start_min`; `sign_rules` ids unique. | Measured today: six categories only, no `end==start`, 25 overnight rules. | Run as a test against the asset, so a rebuilt pack cannot silently break the engine. |
| P12 | **Receipt replay** (C4). `evaluate(decode(encode(input)))` equals the original verdict for random inputs. | n/a (receipts do not exist). | This is the property that makes a receipt evidence (section 3). |

### 2.3 Differential tests against the alternate-side calendar

The official calendar is not an independent oracle for the engine: it is the data the engine uses (`asp_calendar_data.dart`, generated by `backend/etl/sync_asp_calendar.py`, 2026 and 2027 only, no weather or emergency suspensions). Use it three ways:

- **D1 statutory is never more permissive than official.** `OverrideState.offlineFallback` merges `statutoryHolidays(y)` under `officialAspCalendarMap()`. For any year the official table does not cover (2028 onward, and the `year-1` entry), the statutory table is the only source. They disagree: statutory marks Memorial Day, Independence Day and Labor Day as ASP-only, official marks them major (meters suspended too); statutory shifts only Sunday holidays to Monday, while official also lists the Friday observance (2026-07-03) and the 2027-12-24 and 2027-12-31 observances. All of these are conservative (the app says "in effect" when the city suspended). Test: for 2026-2027, every date statutory suspends is also suspended by official, and any type difference is in the conservative direction. Hand-checked for 2026-27 (subset holds), not run. The dangerous direction is the one to forbid: statutory suspends a day official does not.
- **D2 drift.** Bundled table versus the `.ics` ingest in `tools/data` (`asp_calendar` manifest entry) on every CI run. Fails on any date or type difference.
- **D3 date arithmetic.** `nthWeekday`, `lastWeekday`, `_observed` and the school heuristic against brute-force day scans for 2020-2040.

Also note: `OverrideState.schoolInSessionToday` (the server's school flag) is stored and **never read**; the engine uses only the heuristic. Verified by grep. The heuristic errs toward "school in session" (spring and mid-winter recess treated as school days), so it errs illegal, but 1,660 pack rules (604 NO_PARKING, 1,056 NO_STANDING) depend on it.

### 2.4 DST: what is real and what is vacuous

- Vacuous: running the evaluator over "DST hours". It never sees an instant.
- Real, at `NycClock`: test `toWall(toInstant(w)) == w` for every wall minute of 2026-2027 except the spring gap; define and test the behaviour for the nonexistent 02:30 and the repeated 01:30 (not verified what `package:timezone` returns here; test it, do not assume).
- Real, at the horizon: on the spring-forward night, a real 24 h stay spans 25 wall-clock hours, but the engine looks 24 wall hours ahead. A restriction starting in the last real hour is not seen. That is a one-hour false-legal band on one night a year. Fall-back errs the safe way. The 180-minute commercial cap and the 7-day guard are also wall-clock differences. Fix (needed for A1/A2 anyway): pass `stayEnd` (a wall-clock instant computed by the caller from the real instant) instead of a bare `Duration`, and test P2 and a spring-forward case.
- Notifications: `AlarmPlanner` converts with `NycClock.toInstant`; add a test that a move-by of 02:30 on spring-forward still yields an alarm before the real deadline.

### 2.5 Mutation-testing plan for Dart (none run)

**Tool.** No mutation tool is installed. Options: (a) a pub package such as `mutation_test` (existence, maintenance and licence not verified; check before depending on it); (b) a small script (about 150 lines, Python or Dart) that copies the repo to a scratch directory outside the working tree, applies one operator at a time, and runs a targeted `flutter test`. Option (b) is the safe default because it needs no new dependency and never touches `mobile/`.

**Prerequisite that decides the cost.** `rule_evaluator.dart` imports `curb_l10n.dart` (which imports `dart:ui`), so the engine cannot run under plain `dart test`; each mutant needs `flutter test`, tens of seconds for compile and start. Finish option (a) from `engine_import_exceptions.txt` (inject the strings or a `Citations` object) and engine tests run under `dart test` in about a second or two. My estimate (not measured): roughly 300 to 450 mutants, so about 10 minutes under `dart test` versus 2 to 3 hours under `flutter test`.

**Files, in priority order.**
1. `lib/core/engine/rule_evaluator.dart` (706 lines, about 120 branch-bearing lines by a crude grep).
2. `lib/core/models/override_state.dart` (`NycClock`, holiday maps, school heuristic, `nthWeekday`, `lastWeekday`).
3. `lib/core/models/curb_models.dart` (`SignRule.appliesOnWeekday`, `fromRow`, `RuleCategory.fromDb`).
4. `lib/core/models/data_freshness.dart` (`alertsStatus`, `packAgeDays`).
5. `lib/core/session/paper_sign_rules.dart` (date-to-weekday mask).
6. `lib/core/engine/destination_ranker.dart` and `spot_likelihood.dart`.
7. `AlarmPlanner` in `lib/core/notifications/alarm_scheduler.dart` (moveBy to alarm times).
8. `FusionMath.fuse` ambiguity logic.

**Operators.** Relational swaps (`<` `<=` `>` `>=` `==` `!=`); `&&`/`||`/`!`; `isBefore`/`isAfter` swap; constant plus/minus one on `5` (grace), `180`, `21*60`, `5*60`, `15.0`, `3.0`, `45`, 6 and 7 days; enum case swaps among `Verdict`, `FindingSeverity`, `Uncertainty`; deletion of each `add(Finding(...))`; `??` removal; return-value replacement. **Exclude** string arguments to `CurbL10n.t.*`, `_hm`, `_dayHm`, `_stay`, `Citations`, `toString` (display only).

**Process.** Run the targeted tests green first and record the time; collect line coverage (`coverage` is in the pub cache) and list uncovered engine lines separately (uncovered equals automatic survivors); mutate only covered lines; a timeout counts as killed; one flutter process at a time.

**Expected equivalent-mutant classes (predicted, to be confirmed one by one):**
- E1: `end.isAfter(from)` to `!end.isBefore(from)` in `windowsFor`: a window ending exactly at `from` is neither active (`contains` is end-exclusive) nor next (needs `start.isAfter(now)`).
- E2: `span = horizon + 1h`: the extra hour is re-filtered by `next.start.difference(now) <= horizon`.
- E3: `rank()` scale `*10` (category priority is below 10) and the `?? 9` default: only reorders ties, which affects `governing`, not the verdict.
- E4: `moveBy` min search `isBefore` versus `!isAfter`: ties only.
- E5: `first = day-1` in `windowsFor` is NOT equivalent, but it survives unless a test has an overnight window; the pack has 25 overnight rules, so write one.
- E6: `graceUntil` max-selection `isAfter`: only matters with two overlapping grace windows.
- E7: unreachable-by-construction paths such as the `Verdict.forbidden => governing!` null assertion.

**Predicted survivors before hardening (from reading the tests):** commercial cap and 7-day thresholds, `_isOvernight` boundaries, stadium lockout, `schoolDaysOnly`, `permitExempt`, holiday suspension, meter plan, hydrant exactly 15 ft, pack-age 45 days, `fitBufferFt`. Each needs a named boundary test.

**Gate.** All hard-severity paths in `evaluate` and `windowsFor`: zero unexplained survivors. Overall engine file: at least 95% killed after excluding classified equivalents. Every survivor recorded in a checked-in survivors file with a reason. Mutation score measures test strength, not correctness: it is not evidence the engine matches the law. That needs the oracles in 2.3 and field audit labels (section 8).

## 3. C4 verdict receipts as evidence

**Verdict: change** (keep the idea, rebuild the contents and the claim).

Strongest objection: a hash chain signed with a key the owner holds, timestamped by the phone's own clock, at a position that can be spoofed, proves nothing to a third party. The holder of the key can regenerate the whole chain; tamper-evident only holds if the head is anchored outside the phone. It also records what the app *said*, which is not a defense to a summons; a record that says "legal" on a block whose sign says otherwise could encourage over-reliance, and a record that says "Not sure" is adverse if exported.

What exists today (Verified): `ParkRecord.dataFor` already stores position, accuracy, method, ambiguity, segment, verdict name, English headline, first six findings (English text), `dataRevision`. It lacks `uncertainty`, rule ids, mission and profile class, overrides freshness, mock flag, fix age, and anything replayable. It stores localized strings, so the same record would read differently after a language change.

Concrete fix:
1. **Replayability over signatures.** Store the canonical `EvalInput` snapshot (the rules used, mission, profile class, `permitExempt` declaration, overrides version and freshness state, `packBuiltAt`, `unreadableSigns`, `sideUnconfirmed`, location-trust state) plus the enum outputs (`verdict`, `uncertainty`, `moveBy`). Any later reader can re-run the pure engine and compare (P12). Pack hash alone is useless if the old pack is not kept.
2. **Store enums and ids, never display strings.**
3. **Time.** Record phone wall time and `elapsedRealtime`; compare with the last server `fetchedAt` or HTTP `Date` header already seen; flag skew above a few minutes ("clock may be wrong").
4. **Location trust fields** from section 4.
5. **External anchor that adds no host.** Offer "email me my chain head" through the share sheet: the mail server's timestamp is a third-party anchor and the app makes no new request. Any free timestamp-authority option adds a host and needs the C1 allow-list and owner opt-in (not verified which free services are acceptable).
6. **Rollback and truncation:** a monotonic counter in each record; the verification screen reports gaps.
7. **Copy:** "This shows what the app displayed. It is not proof the sign matched and not a defense." Do not call it "legal proof" anywhere in UI or the Masterfile.
8. **Key honesty:** a software key in `flutter_secure_storage` is not hardware-bound; whether Ed25519 is available in the Android Keystore on the Fold 5's API level was not verified. Do not claim hardware backing without checking.
9. Export of a "Not sure" receipt must be an explicit user choice, with the uncertainty shown.

Metric gate before release: replay-equality on 100% of 10,000 random inputs (P12), a test proving the receipt's uncertainty always equals what the hero showed (finding 1), a test proving edited/removed middle records are detected.

## 4. C10 location trust: mock location and impossible jumps

**Verdict: change** (right idea; premise is wrong and scope is too small).

Strongest objection: "mock-location flag already on fixes" is false for the parking path (finding 2), and the three-state problem is bigger than mock and jumps. Today `fuse` only reports `ambiguous` when the best two candidates are an opposite-side pair with margin below 2.0. A bad fix that lands on the wrong block along the street, or an accuracy of 60 to 120 m with the radius clamped at 120 m, yields a confident verdict. `FusedFix.confidence` is computed and then read by nothing (grep: no consumer outside the engine). Verified.

Fix: a `LocationTrust` value in `EvalInput` with a precedence list, rendered by `VerdictSummary` the same way `Uncertainty` is:

| State | Trigger | Effect on "Yes" |
|---|---|---|
| mocked | geolocator `Position.isMocked` true on the fix used (add the field through `GpsSource`, `PinpointSample`, `FusedFix`) | "Not sure: location may be unreliable"; mark receipts `mock=true` and exclude from metrics |
| jump | speed implied by (distance/time) from the previous fix above a bound, or fix older than 60 s (the detector already uses 60 s and 50 m in `needsFreshFix`) | same |
| coarse | accuracy above about 20 m | "Not sure" unless the candidate set is a single block with margin; show accuracy |
| along-street ambiguity | the top two candidates are adjacent blocks with small margin (not only an opposite pair) | `sideUnconfirmed`-style prompt to confirm the block |
| ok | none of the above | unchanged |

The thresholds are proposals, not measured. Note: the flag only catches accidental mock use (a developer-options app left selected, the owner's own field tests); a rooted or hooked phone defeats it, so it must never be sold as anti-fraud. Also add a **clock sanity** state: phone clock against server `fetchedAt` and `valid_until`; an off clock changes every window result.

Metric gate: not-sure-because-location rate (new, track by cause), and zero confident "Yes" in a replay of recorded drives with injected jumps. Verified: not run.

## 5. Per-idea review

Verdicts are: keep, change, drop, defer.

### A1 Arrive-and-park mode (with the "cruising estimate")

**Verdict: change** (ship the ranking; drop the "minutes of cruising" number).

Strongest objection: `SpotLikelihood` weights are "judgement calls, not fitted to data" (its own comment), it has never been compared with an outcome, and A1 would convert it into a time. A minute figure suggests precision nobody has. Other defects feeding A1 (Verified): `usableCurbLengthFt` is block-face length, so "long curb: room for about 4 vehicles" ignores driveways, hydrants and bus stops (`slotsFor` is `floor(usable/required)`); "light ticket activity" adds +5 as a demand proxy, which treats low enforcement as availability and conflicts with C11; `ruleCount == 0` costs only 3 points; `Uncertainty` is not an input; `WalkEstimate` is straight line times 1.3 although a walking graph (`nyc_walk.cwg`) ships, and the Bronx has rail, river and expressway barriers where straight-line is wrong.
Fix: ordinal bands only ("usually easy / mixed / hard to find"), no minutes, until calibrated; `Not sure` curbs rank below confident `allowed`; use the walking graph for walk time; remove the ticket-level term or label it and gate it on the C11 decision; let A1 pass the stay as `stayEnd` (2.4) and test P2; show "no sign data" curbs as unrankable. Disclaimer text stays.
Calibration gate (new): log, locally, "first-ranked curb open on arrival: yes/no" and "legal for the whole stay: yes/no (self-reported or sign-photo)". Report top-1 hit rate and a reliability table of predicted band versus observed open rate. Only with at least 100 owner-logged arrivals per band should any numeric claim appear. Verified: code; Not verified: any calibration.

### A2 Park-until planner / A3 7-day strip

**Verdict: keep** (A2 after the `stayEnd` change; A3 early). A3 is the best "why Not sure" explainer. Strongest objection: both multiply the surface on which the 24 h wall-clock horizon, holidays and overrides matter; a week-ahead strip shows holidays and school days from the bundled calendar (ends 2027) and the school heuristic, and weather suspensions are invisible. Fix: strip cells show source and confidence ("holiday per bundled calendar"), grey cells beyond the calendar's last year, and call out "emergency suspensions are not included". Gate: P2, P4, D1, D2 green. Verified: engine API; Not verified: UI.

### A4 Wait-then-park ("legal in 12 min")

**Verdict: change.** Strongest objection: this tells a person to take a spot at a time when the answer flips from illegal to legal; the cost of a false flip is a ticket. Risks: the phone clock (no skew check), a window end read from the sign while an unparsed sign on the block is the real governing one, and a following window that starts soon after (the countdown must account for the next finding, not just the active one). Also "legal in 12 min" is weaker than the sign: signs say what the sign says, and enforcement before the minute is not safe. The doc's own note "show 'not checked' when feed is stale" is right but incomplete: ASP suspensions can also arrive from sources the feed cannot see (weather suspensions are not machine-readable per `tools/gaps/GAPS.md` K9), so a *missing* suspension is not "checked, none".
Fix: show the legal time with a margin ("after 10:35"), never at the exact minute; require a clean location-trust state and a fresh clock; require `uncertainty == null`; no push notification "take it now", only in-app display; disable when `alertsStatus` is not `fresh`; compute the countdown from the first window start after the current end (both ends). Gate: not-sure rate on candidate curbs; reroute rate (people who arrive and the spot is still not legal) from field logs. Verified: code; Not verified: field.

### A5 Errand chain, A6 cost-aware ranking, A7 move-by lock screen

A5: **defer** until A1 is calibrated; chaining multiplies error. A6: **keep**; the idea notes "show the pack date beside the price", also show rate source; meter rates in the pack are `rateCentsPerHour` that may be null (`MeterZone`), and rank must treat null as unknown, not as free. A7: **keep**; one correctness check: the notification must come from the same `moveBy` the verdict uses and be re-planned when overrides change (stale alarms are a false-legal at the deadline). Add a test that a changed verdict cancels the old alarm. Verified: `AlarmPlanner` takes `verdict.moveBy`.

### A8 EV and special-use curbs, A9 sign scanner

A8: **keep, gated.** Strongest objection: today an unparsed sign is "unreadable" only for 469 signs on 65 segments, yet the pack says 59,861 signs with 49,621 parsed, so about 10,240 signs (17.1%) were not turned into rules. How many of the remaining ~8,900 are arrows or irrelevant versus real restrictions is not known from the pack. Before adding classes, measure: of the unparsed signs, what share contain restriction words. Metric below ("unparsed-sign leakage"). A9: **defer**; an on-device OCR comparing a photo to the pack will often say "match" for the wrong sign; every disagreement flag is a possible false "illegal", every agreement a false "legal"; needs the M3 ML Kit network check first and a labeled test set of real Bronx signs. Verified: pack counts; Not verified: the unparsed breakdown.

### 8.2 On-device availability model ("usually easy at 7 pm")

**Verdict: defer (low priority).** Strongest objection: learning only from the owner's own sessions is survivorship data. The app sees where you parked (successes), not where you circled or gave up, so "usually easy" is biased upward; blocks get a handful of observations in months, so most block-hour cells have n of 0 to 3; weekday and weather effects confound. Fix if ever built: log failures explicitly ("had to circle more than 10 min"), use a Beta prior with a minimum n before any hint appears ("not enough data" otherwise), show the count ("2 times"), expire after a season. Gate: none of the hint appears under n of 8 per cell; reliability table against held-out sessions. Verified: not applicable (not built).

### B1 Film shoots and permitted events

**Verdict: change.** Strongest objection: the data are coarse and text-keyed. The existing permit join (street name to every segment on a street) is the cautionary tale: 82,360 rows, 66% of segments, null purpose, 7,915 segments "active" at noon today. A film-permit "parking held" field is free text naming street spans; parsing it errs both ways: a loose match flags the whole street (false caution, cry wolf), a failed parse silently drops the permit (false legal). Permit feeds also lag cancellations and reschedules; the dataset ids and update cadence are marked verify in the doc and I did not verify them.
Fix: (1) three states only: matched caution, "permit exists on this street, block unclear" (info), none-found-in-data-fetched-at-T; never print "no film shoot", print "no permit found in data from T"; (2) match at block level only when the street span parses against known cross streets, else street-level info; (3) cap prevalence (metric below), show the permit window verbatim and by default treat missing hours as "whole day" only for the caution, never for a hard finding; (4) TTL on the feed; when stale, keep cached cautions until their end date but label them with age and show "not checked" rather than silence; (5) the "only 2025 and 2026 rows" filter must use the permit's end date, not the issue date, or old rows leak in. Never `Verdict.forbidden`; the doc already says this, enforce it in a test (a feed finding is never hard). Verified: existing permit behaviour and counts; Not verified: film dataset.

### B2 Snow routes and flood zones

**Verdict: change.** Strongest objection (Verified in code): `ov.snowAlert` is a city-wide soft finding on every curb when the forecast flag is on, so it already cries wolf without route knowledge, and `ov.floodWarning && seg.floodProne` can never fire on this pack, because **0 of 12,104 segments have `flood_prone = 1`** (queried). So B2's flood half would be the first real flood data, not an improvement of one. Forecast (NWS) is not a declaration: DSNY snow-emergency declarations and a stormwater scenario map are different things, and "this block floods tonight" overclaims the scenario map ("if X inches per hour"); a missing declaration feed means the app cannot say a route is *not* in effect.
Fix: wording "in a heavy-rain scenario this block floods" and only shown with an NWS flood watch or warning; snow routes as a localized caution when a snow alert is on (and remove the city-wide caution from non-route curbs so the signal means something); hard only if a machine-readable official declaration is found (not verified to exist), otherwise soft; "not checked" state when the forecast is older than the alerts max age (`kAlertsMaxAge` is 3 h). Gate: caution prevalence cap (metric below); false-caution check against the next day's declared events. Verified: code and pack; Not verified: datasets.

### B3 Hydrant and bus-stop geometry check

**Verdict: change.** The engine already hard-forbids at 15 ft or less (`hydrantClearanceFt`), driven by `nearestHydrantFt` within 40 m. Strongest objection: a GPS fix with 8 to 20 m error cannot support a 4.6 m (15 ft) threshold in either direction, yet the engine takes the distance as exact: a car 20 ft from a hydrant on a fix that is 8 m off may read "forbidden", and the reverse reads "legal". Fix: pass accuracy into the hydrant test; show "hydrant within about N m: check the distance yourself" when the interval straddles 15 ft, instead of a hard `forbidden` or silence; the map list never evaluates hydrants (`refreshNearby` passes none), so state that. This also satisfies the doc's own "say we cannot measure this".

### B4 Seasonal rules, B5 Tow-risk note after a "Not sure" park

B4: **keep** (only if parsed, else Not sure). B5: **keep**; it is the cheapest way to produce labeled data for the unparsed-sign question. Add the photo prompt to the metrics (rate of photo capture after Not sure).

### Section 1 ranking, "ranking ideas for gaming risk"

Today (Verified, `destination_ranker.dart`): order is verdict bucket, then likelihood score, then straight-line distance, then segment id. Gaming and bias risks:
- Not sure ranks as legal (finding 6). Fix as above; add P13.
- Likelihood uses ticket level, which measures enforcement. A "light ticket activity" bonus steers people to under-enforced blocks and looks like ranking by an enforcement-demographic proxy (C11). Decide explicitly; if kept, label it in the reasons and exclude it from the ordering key.
- Self-reinforcing signals: if on-device availability (8.2) or any future crowd data feeds the ranking, a popular recommendation fills the spot it recommended. Do not rank on data the ranking itself generates unless it is shrunk and decayed.
- Determinism: tie-break by segment id is good (keeps order stable); add permutation-invariance property.
- Hidden constants: weights (+15, +7, -25, ...) are not covered by a data-driven check; add a "no NaN, in 0..100, forbidden is 0, adding a closure never raises the score" property (P14).

### C-series and others (brief)

- **C1, C2, C3, C5, C7, C8, C9:** outside my lens; no detection objection, with two notes: C7 should also list exported components after D1 adds deep links, and C1's ledger should record non-network outbound intents.
- **C11** keep, but see the ticket-level conflict above.
- **D1 Zero-permission auto-park:** **keep**, with one detection note: a park started from a deep link has no fix quality metadata until the one-time position arrives; the verdict must wait for it and show the location-trust state.
- **E-series, F-series:** F1 (open export) **change**: exporting rules without the uncertainty fields (unparsed signs, unreadable counts) would publish false confidence at scale; include them. F3 never claim a ticket is invalid (already stated).
- **Section 8 items 1, 3, 4:** item 1 federated rule checks depends on a trustworthy "match" bit; defer. Item 3 digital twin inherits every verdict gap here; defer until P-suite passes. Item 4 car-as-sensor: defer (privacy and noise).

## 6. Missing detections (add these)

| ID | Detection | Why |
|---|---|---|
| M1 | **Receipt/verdict parity:** the park record stores `uncertainty`, location trust, alerts freshness, and a test proves it equals what the hero displayed. | Finding 1. |
| M2 | **Location trust state** (mock, jump, stale, coarse, along-street ambiguity) in `EvalInput`. | Finding 2, C10. |
| M3 | **Unparsed-sign leakage monitor:** per pack build, the share of unparsed signs that contain restriction words (NO, PARKING, STANDING, STOPPING, EXCEPT, AM/PM, hours, days) and are not in `sign_notices`; fail the pack build above a threshold. Today: 10,240 unparsed of 59,861 versus 469 flagged. | The largest silent false-legal source is data, not code. |
| M4 | **Clock sanity:** phone clock versus server `fetchedAt`/HTTP `Date`; a skewed clock changes every window result. | Not in the idea list. |
| M5 | **Overrides freshness folded into the verdict.** `alertsStatus` (fresh/stale/never) drives only the banner. An `allowed` with `OverrideState.fromServer == false` has no uncertainty, though stadium lockouts and weather are unknown offline. | Verified: no `fromServer` use in the engine. |
| M6 | **Unknown-category guard** (finding 5) plus the P11 pack-contract test. | Latent false-legal. |
| M7 | **Permit-exemption conditional:** `permitExempt` skips a rule completely when the user's self-declared permit matches (1,613 NO_STANDING rules exempt `pppd`, 859 NO_PARKING rules exempt `clergyPressOfficial`). The result reads as a plain "Yes". Show "Yes with your permit (check the sign's conditions)". Property: a user with no permit never has a rule skipped. | Verified in `evaluate` and pack query. |
| M8 | **Temp-source failure surfaces as Not sure.** `PaperSignRules.build` swallows a malformed vault row (logs only), and the ID-less skip drops a restriction the user scanned. A skipped paper sign must set an uncertainty or a visible warning. | Verified in `paper_sign_rules.dart`. B1/B2 will use the same pattern. |
| M9 | **Silent-catch to zero:** `unreadableSignsForSegments` catches any read error and returns an empty map, which means "no unreadable signs" and removes the doubt. Distinguish "table absent in an old pack" from "read failed". | Verified in `local_curb_db.dart`. |
| M10 | **Comment-versus-code drift:** the evaluator's permit comment says hard closures "come from the street-closure feed", but `closures` are explicitly "informational; the rule engine never reads them" (`session_controller.dart`); a roadway closure only lowers the likelihood by 25 points and leaves the verdict `allowed`. Decide and test. | Verified. |
| M11 | **Entry-point agreement test** (P9). | Verified map-versus-park divergence. |
| M12 | **Cry-wolf monitor:** share of curb faces in each caution class on a typical day; alarm when any single feed's caution exceeds a cap. Today permits alone give 65.4%. | Finding 3. |

## 7. Release gates: which metrics gate which idea

Definitions (computed on labeled audit data from the Field Test Kit and sign photos, per segment and time):

- **False-legal rate (FLR):** confident "Yes" (`allowed`, `uncertainty == null`) when a human reading the sign says "No". Report separately by cause (unparsed sign, wrong side, wrong block, stale override, exempt mis-parse, DST band).
- **Not-sure rate (NSR):** share of evaluations shown as "Not sure", by cause. Both a ceiling (useless if too high) and a floor check (suspiciously low means the detector is not firing: the pack has 0.5% of segments with flagged unreadable signs, which is low next to 17% unparsed).
- **Stale-data rate (SDR):** share of verdicts produced with overrides not `fresh`, pack older than 45 days, or any temp feed past its TTL.
- **Reroute rate (RR):** share of arrivals where the first-ranked curb was not usable (illegal on arrival, no spot, or user rejected). Needs local logging.
- **Caution prevalence and precision (CP):** share of curb faces carrying a feed-derived caution on a typical day, and the share of cautions confirmed by a sign photo or the user.

Statistical honesty: with zero false-legals in n labeled cases, the 95% upper bound is about 3/n. To claim FLR below 1% needs at least 300 clean cases; below 0.1% needs about 3,000. Do not print a rate below what n supports.

| Idea | Must pass before release |
|---|---|
| C6 (engine hardening) | P1 to P12 green; D1 to D3 green; mutation gate in 2.5; the two disclosed false-legal fixes (DST horizon, unknown category) |
| C4 receipts | M1; replay-equality (P12); chain-gap detection test; copy review |
| C10 | M2; confident "Yes" count zero on injected-jump replays; NSR by cause tracked |
| A1 | FLR on ranked-first curbs no worse than non-ranked; RR measured; no minute estimate until the calibration table exists; Not sure never above confident legal (P13) |
| A2, A3 | P2, P4, D1, D2; SDR shown in UI |
| A4 | M4, M5; FLR for "legal in N min" cases measured separately (target zero in the audit sample); only displayed with fresh data |
| A5 | defer; A1's RR first |
| A6 | rate source and pack date shown; null rate treated as unknown |
| A7 | alarm re-plan test; DST alarm test |
| A8, A9 | M3 threshold; labeled sign set |
| B1, B2 | M12/CP cap (propose: no feed above about 10% of faces on a typical day; the number is a starting proposal to be set from data); feed finding never `forbidden` (test); TTL and "not checked" state; false-caution rate against next-day reality for 4 weeks |
| B3 | accuracy-aware hydrant interval; map versus park agreement |
| 8.2 | minimum-n rule; reliability table |
| F1 export | export carries uncertainty fields |

## 8. Ground truth: what to build to stop guessing

The Field Test Kit (`research/FIELD_TEST_KIT.md`) is the natural source. Add a sign-audit sheet: for N blocks and times, a photo of every sign on the face, the human-read verdict ("legal for 2 h?"), and the app's verdict with uncertainty. That one dataset feeds FLR, NSR, the M3 unparsed-sign check and the A1 calibration table. Without it, every threshold in this document is a proposal.

## 9. Not verified, stated plainly

- No mutation tool, property test or differential test was run or exists yet.
- Film permit, event, snow route and flood dataset ids, cadence and field semantics (the idea doc marks them "verify"; I did not).
- Whether `package:timezone` resolves the nonexistent 02:30 forward or back.
- Whether Ed25519 or hardware-backed signing is available on the Fold 5's Keystore.
- Legal scope of the 5-minute grace for commercial-loading-only and meter rules, and the legal effect of PPPD or clergy exemptions.
- What the roughly 8,900 unparsed signs that carry no notice actually are.
- Device behaviour of anything (nothing here was device-tested).
