# Navigation Tier Ladder

Every navigation feature, ordered from the quickest win to the hardest. "Built" means the code exists and passes simulated tests on a desktop. **Nothing here has been run on a phone or in a car yet.** Status as of 2026-12-02.

## How the tiers are cut

| Tier | What it means | Typical effort |
|---|---|---|
| 0 | The basics that make it a working navigation app | done |
| 1 | Quick wins: data already in hand, small code | hours each |
| 2 | Solid additions: new data or new phone plumbing | a day or two each |
| 3 | Hard: platform review, missing data, or large design work | weeks, partly outside our control |
| 4 | Blocked on someone else (Apple, Google, a legal call) | not ours to schedule |

## Tier 0: the basics (built, unreleased)

| Feature | Status | Honest limit |
|---|---|---|
| Citywide road graph, all five boroughs (107,675 street segments, one-way aware) | Built | Built from the city's street centreline file. No turn restrictions, lanes or signals exist in it. |
| Router with turn costs and no illegal U-turns | Built | Turn costs are first guesses until field tests |
| Named turn-by-turn instructions and spoken prompts | Built | English only |
| Offline address, street and intersection search for every borough | Built | House numbers are interpolated along the block, so they are approximate |
| Live guidance: follow the route, detect off-route, reroute, arrive | Built | Simulated drives only |
| Drive screen with map, preview, mute, end, "Park here" on arrival | Built | Never opened on a device |
| On-foot and on-wheels look: no walking wording while a car is connected | Built | 10 second grace after disconnect |

## Tier 1: quick wins

| Feature | Status | Honest limit |
|---|---|---|
| Rush-hour timing by borough, weekday and hour | Built | From arterial and highway sensors only; Bronx coverage is thin; estimates |
| Construction closures avoided (today's city feed) | Built | Match is by position plus street name; a missing name means the closure is ignored |
| Weather-aware times and snow-plow priority streets | Built | Multipliers are our assumptions, not measurements; plow letter meanings unconfirmed |
| Tolls and congestion toll: prices, E-ZPass or mail, cheaper-route offer, avoid-tolls routing | Built | Rates read from agency pages on 2026-12-02 and they change, so the app shows the date; collection direction verified only for the Verrazzano |
| Speed limit shown during guidance | Built | Hidden where the speed is a default guess |
| Keep the screen on while navigating | Built | Android flag, reference-counted |
| School-zone speed camera warning | Built (note only) | DOT does not publish camera locations; cameras run 24/7 in about 750 school zones |

## Tier 2: solid additions

| Feature | Why it is not Tier 1 | Honest limit |
|---|---|---|
| Location while the screen is off (foreground service) | New permission and notification | Android battery rules vary by phone maker |
| Truck routes and low-bridge avoidance | Needs bridge matching against the state height-restriction list | Heights are for posted clearance only |
| Find parking near the destination, then hand off to "Park here" | Joins two existing systems | Parking data differs a lot by borough |
| Voice prompts tuned to speed (time to turn, not fixed distance) | Needs real drive data | Tuning needs field tests |
| Walking for the whole city | Built (walk graph, router, Walk screen; not device-tested) | Staten Island not walk-connected |
| Parking for the whole city | Large data build: sidewalks, crossings, signs, meters for five boroughs | Bronx only so far; other boroughs need their own checks |
| Translated navigation text | Seven languages, with voice | Review by native speakers needed |
| Regional map packs to keep the install small | Only worth it if load time on a phone is slow | Not yet measured on a phone |

## Tier 3: hard

| Feature | What makes it hard |
|---|---|
| Android Auto navigation screens (NAVIGATION category) | Needs a Play manual review and simulated-navigation proof; parked-only testing for safety |
| Lane guidance and junction views | Lane arrows and turn restrictions are not in any free city dataset |
| Anonymous live traffic from our own users | Privacy design first: only anonymous groups of at least 5, no plate, vehicle or summons fields |
| Turn restrictions (no left turn at X) | Open data covers only about 2% of Bronx segments |
| Signal timing and "green wave" hints | No open feed |

## Tier 4: waiting on someone else

| Item | Who decides |
|---|---|
| CarPlay maps entitlement | Apple (approval not confirmed) |
| Play Store navigation listing | Google review |
| Using OpenStreetMap data (share-alike licence) | You |
| Permission emails, lawyer review, signing key, developer accounts | You |

## Order of work from here

1. Tolls and toll-avoidant routing (done).
2. Speed limit, keep-screen-on, school-zone camera warning.
3. Walking and parking for the whole city.
4. Foreground location service, then truck and low-bridge avoidance.
5. Rebuild the test APK, then start Android Auto navigation work against that build.

*Informational only. Street signs and signals always rule. These notes describe code that has not been tested on a device.*
