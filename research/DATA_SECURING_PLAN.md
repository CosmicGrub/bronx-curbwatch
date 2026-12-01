# Data securing plan: everything the Bronx CurbWatch vision needs

Date: 2026-12-01. Status: the open-data part is built and run (`tools/data/secure_data.py`). The permission, derivation and capture parts are plans only. Nothing here is built into the app.

## 1. What "secured" means here

A dataset is **secured** only when all five are true: a full Bronx copy is on storage we control; it is hashed (SHA-256) in a manifest; its row count matches the live source; its licence and owner are written down; and a refresh check exists. "I found it online" is not secured.

Four tiers:

| Tier | Meaning | Examples |
|---|---|---|
| A. Secured now | Open licence, downloaded, hashed | Footprints, planimetric layers, PLUTO, trees, ramps, hydrants |
| B. Secure by permission | Exists, but terms are unconfirmed or access is gated | NYS 2024 ortho, Mapillary, OTI oblique, DOT street lights |
| C. Derive | No dataset exists; compute it from tier A | Sidewalk width, crosswalk positions, median islands, stoop heights |
| D. Capture ourselves | Nothing exists to download | Street-level photos for hero blocks, a splat of one block |

Forbidden for this app: Google (Street View, Photorealistic 3D Tiles, Maps imagery), Apple, Bing, Mapbox imagery. Their terms bar caching and offline use.

## 2. Tier A: what the script secures

Run: `python3 tools/data/secure_data.py --out <lake>`. It pages each Socrata dataset, checks the row count against the live source, writes `<key>.json` and `MANIFEST.json`, and can re-verify hashes with `--verify`. The data is not committed to git (hundreds of MB); the manifest is committed at `tools/data/MANIFEST.json`.

Measured on 2026-12-01 (every file re-verified against its hash with `--verify`):

| Key | Dataset id | Role in the app | Bronx rows | MB | SHA-256 (first 12) |
|---|---|---|---:|---:|---|
| footprints | `5zhs-2jue` | building footprints + height_roof | 116,802 | 95.7 | `8635b7b26a3b` |
| sidewalk | `52n9-sdep` | planimetric sidewalk polygons | 7,667 | 82.0 | `abeba88074a1` |
| curbs | `5xvt-8cbk` | planimetric curb lines | 36,149 | 71.2 | `903eee2d76a1` |
| roadbed | `i36f-5ih7` | planimetric roadbed polygons | 16,379 | 82.9 | `0b5f006b15b9` |
| plazas | `ue2e-9jm2` | public plazas | 408 | 0.6 | `5baa3c8f4423` |
| pluto | `64uk-42ks` | lot use, floors, year built, retail area | 89,384 | 130.5 | `e72efd223a81` |
| bes | `bsin-59hv` | building elevation and subgrade (stoops) | 98,929 | 67.2 | `43ff01a2050e` |
| trees2015 | `uvpi-gqnh` | street trees: species, DBH, health | 85,203 | 77.8 | `7e29dda9d788` |
| trees_now | `hn5i-inap` | forestry tree points (current) | 196,814 | 97.6 | `8bea5ca6ad87` |
| ramps | `ufzp-rrqu` | pedestrian ramps: width, slope, condition | 29,316 | 18.7 | `a873470c9250` |
| hydrants | `5bgh-vtsn` | fire hydrants | 15,261 | 3.4 | `26e909e79bee` |
| benches | `esmy-s8q5` | street seating | 1,610 | 1.0 | `1265434dbdca` |
| linknyc | `s4kf-3yrf` | LinkNYC kiosks | 255 | 0.2 | `a3f3e45fd73e` |
| speedhumps | `jknp-skuy` | speed humps | 965 | 0.4 | `bd433eba0658` |
| centerline | `inkn-q76z` | street centerline: width, speed, direction | 18,585 | 18.4 | `d22dd689ea37` |
| signs | `nfid-uabd` | parking regulation signs | 69,001 | 36.5 | `ffac7189bf2f` |
| bikeroutes | `mzxg-pwib` | bike lanes and routes | 6,350 * | 3.7 | `e897400ce433` |
| **Total (17 datasets)** | | | | **788** | |

\* Bike routes: paging returned 6,350 rows while `count(*)` said 6,341. The script kept the rows and flagged it in the manifest (`count_matches: false`). Cause not investigated.

Notes:
- The Bronx filter is a bounding box (S 40.7856, W -73.9339, N 40.9176, E -73.7655) for geometry datasets, so a few rows near the Westchester and Queens edges are included. That is deliberate: it keeps walking views at borough edges whole.
- Socrata returned a transient HTTP 503 on one dataset during probing. The script retries five times. Plan for upstream outages.
- Not in the script yet (needs a different download path): the NYC 3D Building Model zips (257 MB multipatch), DEM (26.6 GB), LiDAR (about 180 GB). Do not mirror the last two; derive small height rasters instead.

## 3. Tier B: permissions to secure (send these)

| Owner | Ask | Contact | Why it matters |
|---|---|---|---|
| NYS ITS Geospatial Services | Written permission to cache and bundle 2024 (and 2025) ortho tiles in a shipped app; native 6-inch source; Bronx 2025 coverage | `nysgis@its.ny.gov` (confirmed from the service page, which lists no licence text) | The only free source near 0.3 m. Without permission the fallback is USGS NAIP at 1 m |
| Mapillary (Meta) | Developer token; written position on CC BY-SA share-alike inside an app; face and plate blurring guarantees | `support@mapillary.com` (from their terms) | Only possible street-level photo source |
| NYC OTI | Oblique imagery; 2021+ LiDAR; licence text for the 3D Model and planimetrics | Contact form on the NYC Open Data site (address not verified) | Higher realism, clearer rights |
| NYC DOT | Street-light and pole asset locations; crosswalk marking inventory | Open Data contact on the DOT datasets (not verified) | No public dataset exists |
| NYC DCP | Community-district 3D Model files and terms | Not verified (page returned 403) | Roof shapes |
| NYC Parks | Release date and format of the 2025 tree census | "Trees Count 2025" page | Newer trees |

Draft message (NYS ITS), ready to send after you review it:

> Subject: Permission to cache NYS orthoimagery in a mobile app (NYC Bronx, parking and walking guidance)
> I am building a free mobile app that helps Bronx drivers read street-parking rules. I would like to display tiles from the 2024 NYS ortho service (wms/2024/MapServer) for the Bronx only, cached and bundled offline in the app. The service page states copyright "NYS ITS Geospatial Services" but gives no terms. Please confirm (1) whether this use is permitted, (2) the attribution wording you require, (3) any limits on caching, volume or offline bundling, and (4) whether 2025 Bronx tiles or the native 6-inch imagery are available. Thank you.

## 4. Tier C: derive from what we have

| Missing item | Derivation | Quality |
|---|---|---|
| Sidewalk width | Distance from curb line to the building-side edge of the sidewalk polygon, sampled every 5 m along each block face | Good where polygons are clean |
| Crosswalk positions | Pedestrian ramp pairs across a roadbed gap, plus signal and raised-crosswalk points | Medium |
| Median islands | Holes and gaps in the roadbed polygon | Medium |
| Street lights | Not derivable; place procedural poles at a fixed spacing from curb lines, and mark them as illustrative | Low. Say so in the app |
| Stoop and floor height | Building Elevation and Subgrade (`z_floor`, `z_grade`) | Good |
| Facade style | PLUTO `yearbuilt`, `bldgclass`, `numfloors`, `retailarea` | Procedural, not photographic |
| Roof shape | 3D Building Model (2014), fallback to flat from `height_roof` | Good where unchanged since 2014 |

## 5. Tier D: capture ourselves (optional)

- One hero block photographed by hand and rebuilt as a Gaussian splat (for the Grand Concourse or Arthur Avenue, for instance). The Inria reference code is non-commercial, so use a permissively licensed trainer (Spark renders; Nerfstudio's splatfacto is Apache-2.0 per its repo, to be checked).
- Privacy: blur faces and plates before storing, and shoot only public sidewalks.
- Cost is the owner's time. Sizes are an estimate: about 30 to 70 MB per block.

## 6. Dependencies to secure

Tools (versions to be pinned when first used; none installed or tested yet):
- GDAL/ogr2ogr (reproject and clip), tippecanoe and PMTiles (vector packs), gltf-transform with meshoptimizer and Draco (3D packs), KTX2/basisu (texture compression), Python with shapely and pyproj.
- Runtime: three.js and Spark (WebView prototype), Filament (native fallback), SQLite via Drift (already in the app) for attribute lookups.
- Pin every one in a `tools/data/requirements.txt` and a lockfile. Record versions in the manifest.

Services: Socrata (no key needed at this volume; an app token raises limits), the NYS ortho server, Mapillary (token), a storage bucket for packs (your choice and cost).

## 7. Pipeline architecture

1. **Raw lake** (immutable): the JSON files and manifest. Never edited.
2. **Normalise**: reproject to EPSG:4326 and 2263, clip to the Bronx, drop empty geometry, join PLUTO to footprints by BBL, snap furniture to curb lines.
3. **Pack**: per-community-district packs (12 Bronx districts) in PMTiles and glTF, each with its own version and hash.
4. **Serve**: the app downloads only the district the person needs, with delta updates.
5. **Verify**: a CI job re-counts every source weekly and compares to the manifest (row count and Socrata `rowsUpdatedAt`). A difference opens a refresh task instead of silently shipping stale data.

## 8. Recommendations, ranked

1. Run the secure script on a schedule, keep a second copy, and store the manifest in git. Keep three copies on two media with one offsite (the 3-2-1 rule).
2. Send the NYS ITS email now. Everything photographic depends on that answer.
3. Build the sidewalk, curb and roadbed renderer first (highest realism per megabyte, rights are clear).
4. Join PLUTO to footprints and drive facades from it.
5. Convert the 2014 3D Model for roof shapes only, and check each building's `last_edited_date` against 2014 so renovated roofs fall back to flat.
6. Ship district packs, not one borough pack, so a phone downloads 30 to 70 MB, not a gigabyte.
7. Put an attribution screen in the app listing NYC OTI, DCP, Parks, DOT and NYS ITS.
8. Show data age on every layer ("sidewalks: 2022 survey"). Realism must not look like freshness.
9. Mark every procedural element (lights, facades, crosswalk paint) as illustrative in the app's data notes.
10. Keep verdicts independent of imagery. A parking verdict must never depend on the photo layer.
11. Make the imagery toggle default off, as already planned, with plain wording.
12. Test Mapillary coverage before committing to it: count images per Bronx block once you have a token.
13. Do not use Mapillary imagery if the share-alike answer would force the app's own data to be CC BY-SA. Get that in writing.
14. Hold a manual accuracy check: walk 20 real blocks and compare sidewalk width and curb position to the data.
15. Compare derived sidewalk widths with `ufzp-rrqu` landing widths at corners as a sanity test.
16. Keep Socrata responses as the source of truth, and treat the in-app seed database as a cache.
17. Add a thermal and memory budget to every pack (tile count, triangle count, texture size) and fail the build if over.
18. Store provenance per feature (`source_id`, dataset id, fetch date) so any wrong curb can be traced.
19. Add a data-issues reporting button so residents can flag a wrong sidewalk or missing sign; route reports to the data log, not to the map directly.
20. Plan for a yearly refresh in spring when new NYS ortho and new tree data usually appear (an expectation, not verified).
21. Ask OTI and DOT in the same email thread where possible; one polite contact beats five.
22. Keep an off-ramp: if NYS says no, switch to USGS NAIP at 1 m, and design the ground texture path so the tile source is a single setting.
23. Never put API tokens in the app. Proxy any token-bearing call through the backend.
24. Review the legal text of the NYC Open Data Terms of Use once, and record the date reviewed. This plan has not read the current text.
25. Keep the license manifest next to the data: `licence_note` is only a note until legal review.

## 9. Not verified

- Licence text for the NYS ortho, the 3D Model and the planimetric layers.
- Mapillary coverage.
- The 2025 NYS ortho for the Bronx (a tile returned 404).
- Whether OTI or DOT will share lights, obliques or crosswalk inventories.
- Splat trainer licences and quality on phone-captured Bronx blocks.
- Pack sizes (estimates).

## 10. Decisions for the owner

1. Approve sending the NYS ITS email (draft above).
2. Approve getting a Mapillary token and measuring coverage.
3. Where to keep the data copies (cloud bucket choice and monthly cost).
4. Whether to capture a hero block yourself.
5. Whether to publish a public "data sources and age" page in the app.
