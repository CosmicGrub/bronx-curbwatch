# Permissions Packet: everything that needs an outside gate

Nothing in this packet has been sent. Every message is a draft for you to review and send from your own account. Contact addresses marked "verify" were not confirmed and must be checked on the agency's own page before sending.

**Principle (your rule, 2026-12-01):** use free, ungated data with minimal conditions. So none of these gates blocks the app. Each item lists what the app does *without* the answer.

## 1. Status board

| # | Gate | Needed for | Priority | App without it |
|---|---|---|---|---|
| 1 | NYC Open Data terms (OTI) | Confirm redistribution of transformed NYC data in a commercial app | Medium | Ship with attribution under the working assumption; keep raw files out of the repo |
| 2 | NYS ITS Geospatial (orthos) | Bundle NYS 2024 ortho tiles offline | Medium | Use NAIP 2024 (public domain, 0.6 m) |
| 3 | NYC DOT street-light inventory | Street-light layer | Low | Users add lights through the anonymous contribution pipeline |
| 4 | NYC Parks tree census 2025 | Newest trees | Low | Keep `hn5i-inap`, re-check monthly |
| 5 | NYC OTI lidar 2021+ and 3D model terms | Better heights and roofs | Low | Footprint heights plus the 2014 model, labelled with their age |
| 6 | Apple CarPlay entitlement | CarPlay build | **High if CarPlay ships** | Android Auto and phone app only |
| 7 | Store accounts and Play/App Store review | Shipping | **High to ship** | Sideload APK |
| 8 | Lawyer review | ODbL boundary, privacy policy, terms of use, NYC.gov terms | Medium | Keep ODbL and CC BY-SA sources out of shipped packs |
| 9 | MTA developer terms (optional) | Transit feeds | Optional | Skip MTA feeds |
| 10 | Mapillary / address datasets (optional) | Street-level features, addresses | Optional | Skip them |

## 2. Draft emails

### 2.1 NYC Open Data / OTI (send via the contact form on the Open Data site; address not verified)

> Subject: Confirming terms for use of NYC Open Data in a free mobile app
>
> I am building a mobile app for Bronx drivers and pedestrians that shows street-parking rules, closures, ramps and sidewalk conditions. It would redistribute NYC Open Data in transformed form inside offline map packs: parking meters and block faces, DOB NOW permits, pedestrian ramps, bus stops, planimetric layers, address points and 311, collision and violation counts aggregated to blocks (no personal data). The Open Data pages describe the data as informational and refer to the NYC.gov terms but do not name a licence.
>
> Please confirm (1) that these datasets may be redistributed in transformed or aggregated form inside a commercial or free app, (2) the attribution wording you prefer, (3) whether any dataset in my list carries separate restrictions, and (4) the correct contact for dataset-specific questions.

### 2.2 NYS ITS Geospatial Services (`nysgis@its.ny.gov`, listed on the service page; verify)

> Subject: Permission to cache NYS orthoimagery in a mobile app (NYC Bronx, parking and walking guidance)
>
> I am building a mobile app that helps Bronx drivers read street-parking rules and helps pedestrians. I would like to display tiles from the 2024 NYS ortho service for the Bronx only, cached and bundled offline in the app. The service page gives a copyright line but no terms. Please confirm (1) whether this use is permitted, (2) the attribution wording you require, (3) any limits on caching, volume or offline bundling, and (4) whether features derived from the imagery may be shipped, and whether 2025 Bronx tiles or the native 6-inch imagery are available.

### 2.3 NYC DOT (Open Data contact on a DOT dataset page; verify)

> Subject: Request for street-light, pole and crosswalk-marking locations
>
> No open dataset lists street-light or pole locations or crosswalk markings. Is there an inventory that DOT can publish or share for the Bronx (location, type, and date of last survey)? It would feed a free pedestrian and parking-safety app. If it cannot be shared, please say whether a public release is planned.

### 2.4 NYC Parks (Trees Count 2025 page; verify contact)

> Subject: Release date and format for the Trees Count 2025 census
>
> Do you have a planned release date and platform for the 2025 street-tree census? The app currently uses the Forestry Tree Points data and would switch to the census when it is public.

### 2.5 NYC OTI (same form as 2.1)

> Subject: Lidar newer than 2018 and terms for the NYC 3D Building Model
>
> Is any NYC lidar or elevation product newer than the 2017/2018 releases available, and under what terms? Please also confirm the licence for the NYC 3D Building Model and planimetric layers when used in a mobile app.

### 2.6 Optional

- **MTA** (developer or data portal contact; verify): ask whether GTFS and GTFS-realtime may be transformed or aggregated into packs, and whether a licence is needed. The published agreement says to host feeds unmodified, not imply endorsement, and not use MTA logos or maps without a licence.
- **Mapillary** (`support@mapillary.com`, from their terms; verify): written position on CC BY-SA share-alike inside a paid or free app, and blurring guarantees. Skipped under the open-data rule.
- **Address data:** read the National Address Database terms and each OpenAddresses source's terms before shipping any address list.

## 3. Platform and store gates (my knowledge, verify on the vendor pages)

| Gate | What it needs | Notes |
|---|---|---|
| Google Play developer account | One-time registration fee, identity verification | Required before a Play release. A closed-testing period may apply to new personal accounts |
| Apple Developer Program | Annual fee | Required for TestFlight, App Store and CarPlay |
| **CarPlay entitlement** | Request to Apple for the CarPlay category the app fits (a parking category exists) | Apple approves by request; without it CarPlay does not run. Plan for review time |
| **Android Auto** | Play review for the car app category | The app must meet the car-app quality rules |
| Play Integrity / App Attest | Cloud project (Google) and App Attest capability (Apple) | The backend has a fail-closed placeholder only; real device attestation is still to be built |
| Release signing key | Created by you, kept offline | The earlier sandbox-made keystore must not ship |
| Privacy policy and data-safety forms | Public URL and truthful declarations | Draft in the Masterfile privacy section; needs your review |
| Hosting account and domain | For the API and pack downloads | Needs billing, set by you. Backend needs `CURBWATCH_MANIFEST_SIGNING_KEY` and `CURBWATCH_REPORT_SECRET` |
| App name and trademark check | Search before launch | A lawyer can confirm |

## 4. Questions for a lawyer (bring this list)

1. Does snapping CurbWatch data onto OpenStreetMap geometry make a whole pack a derivative database under the ODbL? (Current plan avoids the question: no OSM or ODbL Overture layers in shipped packs.)
2. Is the "informational use" wording on NYC Open Data enough to redistribute transformed data commercially, and what attribution is safe?
3. Privacy policy and terms of use for anonymous contributions (k = 5 aggregates, hourly timestamps, install tokens).
4. Liability wording for "informational only: street signs always rule".
5. Whether reports about private-vehicle parking behaviour create any exposure.

## 5. What was not verified

- No address above except `nysgis@its.ny.gov` and `support@mapillary.com` was found on an official page, and even those were taken from the service page and terms text, not from a reply.
- The full NYC.gov Terms of Use, the NYC 3D Model terms and the Mapillary help pages returned 403 to our tools; a person has to read them in a browser.
- Apple and Google process details above are from general knowledge and need checking.
