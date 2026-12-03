# Beyond the box: strong ideas, buildable concepts and protection layers

> **Superseded in part (2026-12-03):** the Security Council reviewed this list. Read `research/COUNCIL_REVIEW.md` for the corrected verdicts and the new order. Corrections to this page: the rule "only k>=5 aggregates leave the phone" is not true of today's app (plate watch, address search and reservation links send user-initiated requests); idea C10's premise was wrong (the mock-location flag exists only on navigation fixes); D1(a) is dropped; ranks 2 and 4 were re-scoped.

Written 2026-12-03 against the code as it stands (app 0.11.0+15 plus unreleased waves 3a to 3i; nothing device-tested). Every idea obeys the standing rules: free and ungated data only, no paid services (donations welcome), only anonymous k>=5 aggregates ever leave the phone, never the plate or summons datasets `nc67-uf89` and `qmh3-uvgq`, never `kj7g-u4gp`, eye comfort everywhere, and informational only (the street sign always rules).

How to read the tables: **Effort** S (days), M (a wave), L (several waves). **Blocked** names an owner decision that must come first. Ideas marked **(verify)** rest on an external dataset or specification whose exact identifier or current terms must be checked before any code is written.

## 0. What the code already does (checked today, so this list does not repeat it)

- All app clock logic runs on New York time regardless of the phone's timezone (`override_state.dart`). This matters because the owner's phone is often in Texas.
- Android backup is off (`allowBackup="false"` plus data-extraction rules) and screens can be marked secure (`secure_screen.dart`).
- The user database is encrypted; crash text is scrubbed of coordinates; every `catch` is gated.
- There is no biometric lock, no network ledger, and the basemap comes from `tiles.openfreemap.org` (so every pan reveals roughly where you are looking).

## 1. The ten to build first

| Rank | Idea | Why it wins | Effort |
|---|---|---|---|
| 1 | **Arrive-and-park mode** (section 2, A1) | Turns two apps (navigation, parking) into one trip: it picks where to park for how long you need, then guides you there and walks you to the door. Nobody else's free app does this with offline legal data. | L |
| 2 | **Zero-permission auto-park** via Samsung Modes and Routines, NFC tag and app shortcuts (D1) | Delivers "it knew I parked" without the background-location permission the app has promised never to ask for. | S |
| 3 | **Network ledger and offline basemap** (C1, C2) | A visible, testable privacy promise: every request the app makes is listed in the app, and map tiles stop leaking where you look. | M |
| 4 | **Verdict receipts** (C4) | A tamper-evident record of exactly what the app said at park time, bundled into the dispute packet. Turns the vault into evidence. | M |
| 5 | **Temporary no-parking sources: film shoots, permitted events, snow routes, flood zones** (B1, B2) | These are the surprise tows. The data is public. They fit the existing "caution" model. | M |
| 6 | **Rules-engine hardening: property tests and mutation testing** (C6) | The verdict is the product. Prove it never gets more permissive when a restriction is added, across daylight-saving changes and holidays. | M |
| 7 | **Park-until planner and 7-day strip** (A2, A3) | "I need this spot until Thursday 6 pm" and a glanceable week of legal and illegal windows per curb. Pure rules engine, no new data. | M |
| 8 | **Vault lock with hardware-backed key** (C3) | Biometric unlock, key held in the phone's secure hardware where present (the Fold 5 has it). The vault holds photos, tickets and plate data. | S |
| 9 | **Fold and Tab features: Flex mode, S Pen hover, DeX, Edge panel** (E1 to E4) | Makes the two owner devices feel designed-for, not merely fitting. | M |
| 10 | **Open curb-data export** (F1) | Publishes the parsed Bronx rules in an open interchange format so other civic tools can use them. Strengthens the "protect what we create, share the open part" stance. | M (verify) |

## 2. Parking intelligence (inside the box, pushed far)

| ID | Idea | How it works | Effort | Notes |
|---|---|---|---|---|
| A1 | **Arrive-and-park mode** | Enter destination and "stay about 2 h". The app ranks curbs within walking distance by: legal for the whole stay, margin before the next restriction, meter cost, and a cruising estimate; routes to the best, falls back to the next on arrival, and ends with the existing walk-back. | L | Built from pieces that exist: discovery ranking, router, walking graph. Needs a "cruising time" estimate that is honest about being a guess. |
| A2 | **Park-until planner** | One question: "until when?" Every curb shows its clean window against that time. Handles "tonight until 8 am for street sweeping". | M | Pure rule evaluation across a horizon; the temp-rule cache from wave 3e makes it cheap. |
| A3 | **7-day strip per curb** | A thin timeline of legal, caution and illegal blocks for the next week, tappable to the exact sign text that causes each. | S | Doubles as the explanation of "why Not sure". Must meet the eye-comfort rule (no saturated red bars). |
| A4 | **Wait-then-park** | Spots that become legal soon (a sweep window ends at 10:30) are shown as "legal in 12 min" with a countdown, and the notification says when to take it. | M | Only meaningful with fresh suspension data; show "not checked" when the feed is stale. |
| A5 | **Errand chain** | Several stops, each with a stay time; the app finds parking for each and warns when a chosen spot expires before you return. | L | Builds on A1. |
| A6 | **Cost-aware ranking** | Include meter rate and max stay (meter data is bundled) in A1 and in "Find parking". | S | Rates change; show the pack date beside the price. |
| A7 | **Move-by on your lock screen and watch** | An ongoing notification with a live countdown ("Move car by 8:00 am, 1 h 12 min"), actionable "Snooze 15 min". Android 16 "Live Updates" where available, ordinary ongoing notification elsewhere. The watch mirrors it with no watch app. | S | Check the alarm planner already handles the countdown text; make the notification reflect the nearest deadline, not just the first alarm. |
| A8 | **EV and special-use curbs** | Parse EV-charging and permit-only signs into the verdict instead of "Not sure". | M | Depends on what the sign text says in the pack; count how many blocks are affected first. |
| A9 | **Sign scanner** | A "sign scanner" that reads a photographed sign on-device (ML Kit exists in the app) and compares it to the pack, flagging disagreements for the dispute packet. | L | Open item M3: confirm ML Kit's own network behaviour before extending it. |

## 3. Temporary and environmental risks (the surprise tows)

| ID | Idea | Source | Effort | Notes |
|---|---|---|---|---|
| B1 | **Film shoots and permitted events as "temporary no parking"** | NYC open data (verify): film permits and permitted-event listings. Keyless, but the app's "only 2025 and 2026 rows" rule applies. | M | Show as caution with the permit's dates and hours; never as a hard "No stopping" (permit data is coarse; see audit finding F1). |
| B2 | **Snow routes and flood zones** | Snow emergency routes (NYC DOT, verify) and stormwater flood maps (NYC open data, verify), combined with the National Weather Service forecast the app already reads. | M | "Storm tonight, this block floods" is a reason to park elsewhere that no sign shows. Bronx low points (Hunts Point, City Island, Soundview) make this real. |
| B3 | **Hydrant and bus-stop geometry check** | Sign data cannot see "15 ft from a hydrant". Add a gentle "check distance to hydrant/crosswalk" note only where open hydrant or crosswalk geometry exists. | M | Informational. Risk: false confidence. Say "we cannot measure this". |
| B4 | **Seasonal rules** | Parks, beaches and "no overnight" areas that change by season. | S | Only if the pack parses seasonal text; otherwise "Not sure". |
| B5 | **Tow-risk note after a "Not sure" park** | If you park on an unreadable block, ask once for a photo of the sign and store it in the vault with the park record. | S | Reuses the existing spot-photo flow. |

## 4. Protection layers (security, privacy, evidence)

| ID | Idea | How | Effort | Notes |
|---|---|---|---|---|
| C1 | **Network ledger** | One audited HTTP client with a host allow-list; the app shows every request (host, size, purpose, time) in Settings, stored on the phone only. A test fails the build if any code adds a new host. | M | The host list is currently scattered strings (`tiles.openfreemap.org`, nyc.gov and others); `tools/audit/host_exceptions.txt` already exists as a starting register. |
| C2 | **Offline basemap file** | One PMTiles-style vector tile file for the city on the phone, no tile requests. Hosted free as a release asset when the pack-host decision is made. | M | Blocked: OSM/ODbL decision (owner). Large file (tens to hundreds of MB). Removes the biggest location leak that exists today. |
| C3 | **Vault lock + hardware key** | Biometric prompt to open the vault; database key wrapped by a hardware-backed key (StrongBox/Knox Vault where present, ordinary Keystore otherwise), optionally bound to biometrics. | S | Needs a clear "forgot/lost biometrics" story: the data is unrecoverable by design, and Delete all my data still works. |
| C4 | **Verdict receipts** | At park time, write an append-only record: time (New York), position and accuracy, side, verdict, the rule ids and pack version/hash, chained to the previous record by hash, signed with a device key. The dispute packet includes it. | M | Honest limit: it proves what the app displayed, not that the sign matched. It is not legal proof, only a contemporaneous record. |
| C5 | **Supply-chain gate** | SBOM (CycloneDX) generated in CI; `osv-scanner` over `pubspec.lock`; third-party GitHub Actions pinned by commit hash; a reproducible-build check of the release APK. | M | `pip-audit` for the backend is in CI (not yet run on GitHub). Reproducible builds need the signing-key decision first. |
| C6 | **Rules-engine hardening** | Property tests (adding a restriction never makes a verdict more permissive; shifting the clock by a whole week gives the same verdict; every daylight-saving boundary hour), mutation testing of the evaluator, differential tests against the official alternate-side calendar. | M | Uses the owner's existing mutation-hardening practice. The verdict engine is where a bug costs a person money. |
| C7 | **Exported-component audit test** | A test that lists every exported Android component and deep link and fails if a new one appears without a reason. | S | Becomes essential once routines, NFC and shortcuts (D1) add entry points. |
| C8 | **Anonymous contribution design** | Batched aggregates with random delay, per-epoch random identifiers (never a stable id), randomised response on sensitive fields, k>=5 enforced server-side and re-checked on the phone. | L | Blocked: needs a backend yes/no. If rate-limiting without identity is ever needed, blind-signed tokens do it without accounts; that is research, not a sprint. |
| C9 | **Transparency log** | A signed, published list of every aggregate dataset released and every app build hash, so anyone can check what left the phone. | M | Blocked: manifest signing key. |
| C10 | **Fake-location and sensor sanity** | Mock-location flag already on fixes; add a visible "location may be unreliable" state to parking verdicts when the flag or an impossible jump is seen. | S | Prevents a confident verdict at a wrong place. |
| C11 | **No biased data, as a written rule** | Never route or rank by crime or enforcement-demographic data. Ticket statistics describe enforcement of parking rules only. Write this into the Masterfile as a design principle. | S | The owner's civic interests make this a deliberate boundary rather than an accident. |

## 5. Getting in and out of the app (entry points that need no permissions)

| ID | Idea | How | Effort | Notes |
|---|---|---|---|---|
| D1 | **Zero-permission auto-park** | (a) A documented deep link `bronxcurbwatch://park`; a Samsung Modes and Routines recipe "when the car Bluetooth disconnects, open that link". (b) An NFC sticker on the dash that opens it on tap. (c) Android Auto disconnect (already seen by the car code). All three start a foreground action; none uses background location. | S | The app asks for the one-time position when it opens. Requires the C7 audit. Shipped as a Settings page with the exact routine steps. |
| D2 | **Quick Settings tile and shortcuts** | "I parked here", "Where's my car", "Park now" on the long-press icon menu and as a tile. | S | Pure Android resources. |
| D3 | **Voice** | Assistant/Bixby shortcuts for "where did I park". | S | Phrase support differs by assistant; test on the Fold. |
| D4 | **Share to a passenger or valet** | A text share with the position link and the move-by time, and a printable "valet card". Uses the Android share sheet, no server. | S | A link with a position is personal data; the sheet sends only what the person chooses. |
| D5 | **Eyes-free verdict at the car door** | A short haptic pattern per verdict (legal, not sure, no) and a TalkBack-first sentence. | S | Reuses the walk-back accessibility work. |

## 6. The Galaxy Z Fold 5 and Galaxy Tab S9 FE, used properly

| ID | Idea | How | Effort |
|---|---|---|---|
| E1 | **Flex mode** | Half-folded: map above the fold, verdict and controls below, using the system's fold-state callbacks. | M |
| E2 | **S Pen on the Tab** | Hover over a curb to preview its verdict (the same card as a tap); pen-only drawing of a search area on the map. | M |
| E3 | **DeX and keyboard/mouse** | Pointer hover states, keyboard shortcuts (find parking, locate), resizable windows. | M |
| E4 | **Edge panel and multi-window** | A Samsung Edge panel entry for "Where's my car"; drag a parked-car card into another app as text. | S |
| E5 | **Tab as a garage-door dashboard** | A landscape "parked" view showing the move-by countdown at a glance when the tablet is on a dock. | S |
| E6 | **Watch complication** | A Galaxy Watch tile for the move-by countdown. | L (needs a Wear OS module; A7 gives most of the value for free) |

## 7. Civic and ecosystem ideas

| ID | Idea | How | Effort | Notes |
|---|---|---|---|---|
| F1 | **Open curb-data export** | Export the parsed rules in an open curb-regulation interchange format (CurbLR or the Open Mobility Foundation's curb data work, verify which is current). | M | Gives something back to the open-data commons the app depends on. Check the spec's licence before publishing. |
| F2 | **Local Knowledge Layer with a trust model** | Already on the roadmap. Add: notes are local by default; sharing is opt-in; a note needs k>=5 independent matching notes before it reaches anyone else. | L | Blocked: backend decision. |
| F3 | **"Why was I ticketed?" explainer** | Paste or photograph a ticket and the app explains the code and the dispute window, using only the rules in the pack. | M | Never the summons dataset. Do not claim a ticket is invalid. |
| F4 | **311 loop** | After a "sign missing or unreadable" photo, offer a prefilled 311 report (the tracker exists). | S | Turns the app's "Not sure" blocks into fixes the city can see. |
| F5 | **Open data health page** | A public page generated in CI showing pack date, source row counts and which datasets are stale. | S | Blocked: GitHub Pages is free but needs the repo-visibility decision. |

## 8. Outside the box: bigger bets (research first)

1. **Federated rules checking.** Many phones each check their own block's sign photo against the pack and send only "match / mismatch" bits under k>=5. The pack improves without any photo or position leaving a phone. Needs a backend and a careful privacy review.
2. **On-device parking-availability model.** Learn, on the phone, how often your usual blocks have open spots by hour from your own sessions only, and show it as a private "usually easy at 7 pm" hint. Never uploaded. Needs months of the owner's own data to mean anything.
3. **Curbside digital twin for the Bronx.** Combine the pack, bus lanes, hydrant and crosswalk geometry, and the 2D map into a single "what is legal where, when" layer that other civic projects could use (F1). The map splat concepts (Masterfile 29) become a visual front end later.
4. **Car as a sensor, with consent.** The Android Auto channel can report speed and heading already; a consented, local-only "I drove past a closed block" signal could confirm closures. This is the most privacy-sensitive idea here: build it last, if ever.
5. **Mesh of trust with the sister network app.** The owner's free Wi-Fi roaming project and this app share a user and a promise (no tracking). A shared on-device "privacy ledger" screen could serve both.

## 9. Ideas I deliberately do not recommend

- **A "car moved without me" background alarm.** It needs the background-location permission the app promised never to request, and the Bluetooth signal only exists when your phone is in the car.
- **Routing by crime data.** See C11.
- **Selling or licensing aggregates.** It contradicts the donation-only, zero-spend stance and the open-data commons the app draws from.
- **A hosted account system.** Accounts are the thing that turns an anonymous aggregate into a profile.
- **Live crowd reports of enforcement ("ticket agent here").** Easy to build, hard to keep honest, and an obvious abuse and privacy risk.

## 10. Recommended order

Wave A (quick wins, all permission-light): D1, D2, A7, C3, C7, A3.
Wave B (trust): C1, C4, C6, B5.
Wave C (the signature feature): A2, A1, A6, then A4 and A5.
Wave D (surprise-tow data): B1, B2.
Wave E (devices): E1, E2, E3, E4.
Waiting on owner decisions: C2 (OSM/ODbL), C8 and C9 (backend, signing key), F2 and F5 (hosting), F1 licence check.

## 11. Verify before building

Dataset identifiers for film permits, permitted events, snow routes and stormwater flood maps; the current name and licence of the open curb-data specification; whether ML Kit makes network calls; whether the alarm planner's notification can show a live countdown; whether Android 16 Live Updates are available on the owner's Fold 5 firmware.
