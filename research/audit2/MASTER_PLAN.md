# Master build plan (merged from six audits, 2026-12-03)

Sources: `research/audit2/` CODE_DEPS, NYS_ROADS, NAV_UX, ACTIVITY_TRACKING, SECURITY_LICENCE, BACKLOG_PARKING. Every figure below is from those reports; each marks its own claims VERIFIED or INFERRED. Nothing here has been run on a phone.

## Wave 1: done in this pass
- Battery: the navigation screen no longer rebuilds and resends the route line on every GPS fix (CODE_DEPS P1).
- Fresh install copies the 33.6 MB seed once, not twice (P8).
- Backend: FastAPI 0.165.0 / Starlette 1.10.0 (the old pin carried 14 advisories, incl. a Range DoS on pack download); the daily download cap can no longer be bypassed with a `Range` header (D1, D2), with tests.
- Manifest: CAMERA removed. It was declared but never requested at run time, which makes the system camera intent fail on Android 6+ (AM1); a test guards it.

## Wave 2: next, in order (each one sitting)
1. P2/X1: wire FixRate, lower guidance GPS accuracy/interval adaptively (or delete the dead code). 2. T1: real-SQLite tests (sqflite_common_ffi) before touching DB paths. 3. P6/P7: SQL kind filter, paper-sign cache, lifecycle-gated 60 s tick, batched per-curb reads. 4. E1/E2: extend the silent-catch gate to `on X {}`, `onError:`, `catchError` and log the 38 handlers; MeterDriftGuard errors. 5. FRESH-1: one pack-freshness threshold; the Bronx seed goes "Not sure: old" on 2027-01-15 unless a newer pack ships. 6. Voice: shared SpeechQueue with urgency, keys, expiry (NAV_UX N05, BACKLOG). 7. NAV_UX N01 prompt timing and the far-prompt leg bug; N02 fork/keep/merge cues; N03 exit grammar (NOT a naive `ET n` parse); N06 arrival side. 8. Privacy-policy corrections M1-M11 (SECURITY_LICENCE) and the car-state retention fix. 9. Reroute governor (N10), route-constrained dead reckoning (N11/N14), speed-limit freshness stamp. 10. Persist the unconfirmed-side flag independently of the parking-record setting.

## Wave 3: larger
- Activity tracking (ACTIVITY_TRACKING stages 0-3): user DB `onUpgrade` first; steps from the step sensor (no new permission); Doppler-integrated odometer; "Record this drive" foreground-only; nothing stored as coordinates by default; off by default.
- Truck routing wiring, alternatives (N08), leave-by (N09), Local Knowledge Layer for shortcuts (N12; opt-in, community-reviewed, penalty-only).
- Multi-borough packs: add sign_notices/ticket_risk/street_risk to the four other packs; signed manifest with serial/valid_until; PackSyncService multi-borough; hosting only after owner approval.
- NY State: NYS Streets (CC0) base graph in regional packs (8 regions, 1.7-5.8 MB gzipped each); no turn restrictions, lanes, tolls or ferries without OSM; "toll applies, amount not calculated" until rates are transcribed.

## Needs the owner (nothing the build can decide)
Plate lookup (nc67-uf89: redirect, remove, or written exception); GitHub Releases as pack host; OSM/ODbL yes or no; Ed25519 pack-signing key and CI secrets; LICENSE (Apache-2.0 + data notice recommended); repo is PUBLIC with no licence; privacy policy placeholders [date] [email] [operator]; Apple account and CarPlay entitlement; Play review items; backend yes/no (free tier only); 511NY key (gated); written terms from NYSDOT, Thruway, Bridge Authority; translation reviewers; the 33 MB seed rebuild.
