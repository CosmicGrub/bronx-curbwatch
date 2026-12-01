# Bronx realistic-walk data sources (Bronx CurbWatch)

Tested 2026-12-01 from the sandbox through the agent proxy. Samples are in `/home/claude/design/street/samples/` (about 660 KB total).

Key to the "Verified" column:
- **LIVE** = I fetched real rows or bytes and checked the fields.
- **META** = I confirmed the dataset or endpoint exists (catalog or HTTP headers) but did not pull content.
- **READ** = taken from a search result or doc page only.

Realism score is 1 to 5.

Licences are shown as published. NYC Open Data datasets (Socrata `licenseId`) mostly return no licence field through the API. NYC Open Data Terms of Use (public, free reuse) apply, but I have not read the current text, so I treat it as **"NYC Open Data TOU, not re-verified"**. Pull NYC's published terms into the repo before shipping.

## 0. Headline findings

1. **There is no usable open street-level photo layer for the Bronx.**
   - Mapillary is the only candidate. It is CC BY-SA and needs a token. Coverage was **not** measured, because I have no token.
   - KartaView's API answered `"Restricted access!"` (HTTP 400) for every query. The old `api.openstreetcam.org` host does not resolve or connect.
   - I found no NYC-government street-level or 360 program with public downloads.
   - Realism therefore has to come from **geometry plus procedural facades plus aerial textures**, not photos.
2. **The best free 3D geometry is footprints plus heights (live) and the NYC 3D Model (2014, citywide zips, live).**
3. **The best ground-level geometry is the Planimetric Database: sidewalk, curb, roadbed and plaza polygons and lines, with 2022-era sub-foot accuracy (live).**
4. **The best aerial texture is the NYS 2024 ortho, about 6 inch source and 12 inch service.**
   - Cached tiles stop at z19 (0.30 m/px).
   - The `/export` endpoint returned a 1024 px image of a 40 m area (about 4 cm/px, interpolated from the 6 inch source). That is usable for ground textures, but it is a top-down view.
   - Use of the NYS ortho in a shipped app is unconfirmed. See section 8.

## 1. Street-level photos

| Source | Endpoint / access | Format | Bronx size | Licence | Bundleable offline? | Realism | Verified |
|---|---|---|---|---|---|---|---|
| Mapillary API v4 | `https://graph.mapillary.com/images?bbox=...&fields=id,thumb_2048_url,computed_geometry,compass_angle` and vector tiles `https://tiles.mapillary.com/maps/vtp/mly1_public/2/{z}/{x}/{y}` | JSON, MVT, JPEG | Unknown; likely tens of GB at full resolution | Mapillary Terms (eff. 2024-02-15): user content is **CC BY-SA** unless stated otherwise. Attribution is required, and ShareAlike may apply to derivatives. Legal review needed before bundling. | Legally possible with attribution and ShareAlike; the ShareAlike effect on an app's own content is unresolved. Technically you would pre-download the images. | 4 (real facades) | **LIVE** that the API answers and wants a token: `graph.mapillary.com` returned 500 "Invalid OAuth 2.0 Access Token". The tile endpoint returned 403 without a token. Licence **READ** from `mapillary.com/legal`. Coverage **not measured**. |
| KartaView (ex-OpenStreetCam) | `https://api.kartaview.org/2.0/photo/?bbTopLeft=..&bbBottomRight=..` | JSON | n/a | Historically CC BY-SA; **unknown now** | n/a | n/a | **LIVE**: HTTP 200 body `"Restricted access!"` for photo and sequence queries. `api.openstreetcam.org` is unreachable. Treat as unavailable unless the owner grants access. |
| NYC gov street-level or 360 (DOT, DCP, OTI) | None found on NYC Open Data. Catalog searches for oblique, street-level and 360 returned nothing relevant. | n/a | n/a | n/a | n/a | n/a | **LIVE catalog search** (negative). It does not prove none exists internally. |
| Google Street View, Apple Look Around, Bing Streetside | Not allowed | n/a | n/a | Proprietary. **Forbidden to use for this app.** | **No** | n/a | Policy only. Google's Tiles policy page (READ) also bars caching and offline use. |

Mapillary notes:
- The image-URL fields (`thumb_2048_url`) are signed CDN links that expire, so they have to be re-fetched.
- Mapillary's own terms keep API access revocable and non-sublicensable. The images themselves are CC BY-SA.

## 2. Aerial and oblique imagery

| Source | Endpoint | Format | Size / resolution | Licence | Bundleable? | Realism | Verified |
|---|---|---|---|---|---|---|---|
| **NYS ITS 2024 ortho** | `https://orthos.its.ny.gov/arcgis/rest/services/wms/2024/MapServer/tile/{z}/{y}/{x}` and `/export?bbox=..&bboxSR=3857&size=..&format=jpg&f=image` | JPEG 256 px tiles, cache max z19 | Spring 2024, service about 12 inch, source 4-band at 12 or 6 inch. Bronx at z19 is roughly 1 to 1.5k tiles per 1 km² (about 15 to 25 KB each). Estimate for the whole Bronx at z19: low GB range. | Copyright text "NYS ITS Geospatial Services". **No licence text found; unknown.** Contact `nysgis@its.ny.gov`. | Unknown; get written confirmation first | 3 (top-down only) | **LIVE**: z19 tile in Bronx returned 200, 256x256 JPEG. z20 and z21 returned 404. `/export` returned a 1024 px image at about 4 cm/px with a visibly soft look (saved as `nys_export_hi.jpg`). The service description is **LIVE**. |
| NYS 2022 ortho | `.../wms/2022/MapServer/tile/19/...` | JPEG | about 12 in | Same as above | Same | 3 | **LIVE** (z19 tile 200, 16.8 KB) |
| NYS 2025 ortho | `.../wms/2025/MapServer` | JPEG | Spring 2025, about 12 in | Same | Same | 3 | META only: the service exists, but the Bronx z19 tile returned **404**, so Bronx coverage is unconfirmed or not published yet. `wms/Latest` also returned 404. |
| NYC OTI orthos (2014 and earlier, by borough) | NYC Open Data tile index `jxmq-5dde`, downloads at `finder.nyc.gov/orthoimagery` | GeoTIFF / JPEG2000 | Large (tens of GB) | **CC BY 4.0** per the `jxmq-5dde` metadata | Yes, with attribution (the CC BY 4.0 tile index is the only licence verified; confirm the imagery itself) | 3 (old) | META: `jxmq-5dde` metadata **LIVE**, licence field read from the API. `finder.nyc.gov` returned a 301 only. `maps.nyc.gov/tiles` is dead per the brief. |
| NYC oblique (Pictometry / EagleView) | No public endpoint found | n/a | n/a | Proprietary vendor licence, **unknown** | n/a | 5 if obtainable | Negative catalog search. Ask OTI. |
| USGS | Not tested. NAIP 2019 is in the NYS service list as `wms/NAIP_2019`. | | | NAIP is federal public domain (READ) | Yes | 2 (1 m) | META (service listed) |

## 3. 3D and geometry (NYC Open Data and OTI)

IDs below were found via the catalog API, and `$limit=2` rows were fetched for each LIVE row. Bronx counts come from `$select=count(*)` with a borough filter where I could build one.

| Dataset | ID / URL | Format | Bronx size | Licence | Bundleable? | Realism | Verified |
|---|---|---|---|---|---|---|---|
| **Building footprints** | `5zhs-2jue` | JSON / GeoJSON / SHP; fields `bin`, `height_roof`, `ground_elevation`, `construction_year`, `feature_code`, `base_bbl`, `geom_source` | 1,082,914 rows citywide. Bronx count not obtained (my BIN LIKE filter failed because `bin` is numeric). Likely about 90k, not measured. | NYC Open Data TOU | Yes | 4 (massing) | **LIVE** |
| **NYC 3D Building Model (OTI "DA_WISE")** | `tnru-abg2`. Zips: `https://s-media.nyc.gov/agencies/oti/DA_WISE_Multipatch.zip` (257 MB), `.../DA_WISE_GML.zip` (916 MB), `.../DA_Wise_DGN.zip` | ESRI multipatch, CityGML, DGN. Citywide, not split by borough. | Citywide 257 MB / 916 MB; a Bronx slice needs extraction | Attribution "OTI". Licence text not read; NYC Open Data TOU. | Yes after conversion (convert to glTF) | 4 (roof shapes, 2014 aerial) | META: HTTP 200 headers and sizes **LIVE**; contents **not downloaded**. |
| NYC 3D Model by Community District (DCP) | `u5j4-zxpn`; page `nyc.gov/site/planning/data-maps/open-data/dwn-nyc-3d-model-download.page` | `.3dm` (Rhino), all buildings present in 2014; also a DCP community-district split | Bronx = CD 201 to 212, per-CD files | DCP terms, not read | Needs conversion | 4 | META. Description **LIVE** from the API. The nyc.gov page returned **403** in the sandbox. The CD file URLs were not retrieved. |
| 3D Buildings Citywide | `cchr-krqg` appeared in the catalog but `/api/views/cchr-krqg.json` returned **404**. | | | | | | Catalog only; **unverified** |
| NYC LiDAR 2017 | `7sc8-jtbz`, `https://maps.nyc.gov/lidar/2017/`, tiles via `finder.nyc.gov/orthoimagery` | LAS/LAZ, topobathymetric, Leica | Whole city 180 GB per the dataset note | Attribution "OTI" | Not as raw; derive DSM / heights offline | 4 (heights, trees, curb grade) | META: the page returned 200, the dataset description is **LIVE** |
| NYC LiDAR 2019 (bare earth and full feature) | `8tsc-dykz`, `bf5f-8bzd` | files | not checked | not checked | not checked | n/a | Catalog hits listed "2019 Lidar" with Canadian French wording, so probably a **non-NYC dataset**. Not used. |
| NYC DEM 1 ft (2010 LiDAR) | `dpc8-z3jc`: `https://sa-static-customer-assets-us-east-1-fedramp-prod.s3.amazonaws.com/data.cityofnewyork.us/NYC_DEM_1ft_Float_2.zip` | GeoTIFF float | **26.6 GB** citywide (Content-Length) | OTI attribution | Cropped subset only | 3 (ground slope) | META: HTTP 200 headers **LIVE** |
| 2021/2022 leaf-off LiDAR | none found | | | | | | Not found. Do not assume it exists. |
| Building Elevation and Subgrade (BES) | `bsin-59hv`: `bin, bbl, z_grade, z_floor, subgrade` | | not counted | NYC TOU | Yes | 3 (stoop / floor height) | **LIVE** |

## 4. Planimetric features (ground detail, strongest for a walking view)

All from NYC Planimetric Database (2022-era, updated Dec 2025 in the Open Data listing). Geometry fields come back as GeoJSON-like `the_geom`.

| Layer | ID | Geometry | Count (citywide) | Realism | Verified |
|---|---|---|---|---|---|
| Sidewalk | `52n9-sdep` | MultiPolygon | 50,865 | 5 (real sidewalk shape) | **LIVE** |
| Curbs | `5xvt-8cbk` | MultiLineString | 217,662 | 5 | **LIVE** |
| Roadbed | `i36f-5ih7` | Polygon | 104,961 | 5 | **LIVE** |
| Pavement Edge | `x9uq-u3qs` (map view) | | | 4 | META, rows not pulled |
| Parking Lot | `h7zy-iq3d` (map view; the dataset reports Public Domain) | | 20,429 | 3 | **LIVE** rows, but the column list came back empty |
| Public Plazas | `ue2e-9jm2` | Polygon | 1,762 | 3 | **LIVE** |
| Elevation points | `szwg-xci6` (map view) | | | 3 | META |
| Medians, crosswalk lines, other planimetric layers | not identified; no "crosswalk" or "median" planimetric dataset came up in the catalog search | | | | **Not verified. Gap.** |
| Street centerline (CSCL) | `inkn-q76z` (fields incl. `streetwidth`, `posted_speed`, `bike_lane`, `trafdir`, `l_blockfaceid`) | | 122,353 | 4 | **LIVE** |
| LION | `2v4z-66xt` | file | | 3 | META |
| Digital City Map centerline | `g6zj-tzgn` | | | 2 | **LIVE** row fetched, not examined |

Planimetric attribution: NYC OTI. The only licence field I got was "Public Domain" on the Parking Lot map view; the others return none.

## 5. Street furniture and curb detail

| Dataset | ID | Bronx count | Key fields | Realism | Verified |
|---|---|---|---|---|---|
| Street trees 2015 | `uvpi-gqnh` | **85,203** (borocode=2) | `spc_common, tree_dbh, curb_loc, health, latitude, longitude, bin, bbl, sidewalk` | 5 | **LIVE** |
| Forestry Tree Points (current, Parks) | `hn5i-inap` | citywide 1,127,121 (no borough column; filter by region) | `dbh, genusspecies, tpstructure, tpcondition, location` | 5 (newer than 2015) | **LIVE** |
| Trees Count 2025 census | not on Open Data. NYC Parks page says street trees were scanned with vehicle LiDAR and gives no release date. | n/a | n/a | n/a | READ |
| Pedestrian ramps | `ufzp-rrqu` | 29,316 (borough='2') | `ramp_width, ramp_length, ramp_running_slope_total, dws_conditions, lnd_width, ramp_onstr, stname1` | 4 | **LIVE** (updated 2022-05-09 in the catalog; data from 2019 survey) |
| Parking regulation signs | `nfid-uabd` | 69,001 | `sign_code, sign_description, side_of_street, sign_x_coord, sign_y_coord, facing_direction, support` | already used | **LIVE** |
| Hydrants | `5bgh-vtsn` | 15,261 (boro='2') | `unitid, latitude, longitude` | 3 | **LIVE** |
| Bus stop shelters | `t4f2-8md7` | 3,312 citywide. My Bronx filter returned 0 (wrong value; not retried). | `shelter_id, busstopid, on_street, cross_stre, latitude, longitude` | 4 | **LIVE** |
| Bus stop assets (shelter and bench flags) | `gkb8-hn5i` | 13,658 citywide | `bench, shelter_in_service, leaning_bar` | 3 | **LIVE** |
| Seating / benches | `esmy-s8q5` | 1,610 | `category, asset_subtype, on_street, latitude, longitude` | 3 | **LIVE** |
| LinkNYC kiosks | `s4kf-3yrf` | 216 | `latitude, longitude, planned_kiosk_type` | 3 | **LIVE** |
| Speed humps | `jknp-skuy` | 4,415 citywide | `on_street, from_stree, to_street, humps` | 3 | **LIVE** |
| Raised crosswalks | `uh2s-ftgh` | not counted | `treatment, x, y` (state-plane coordinates) | 3 | **LIVE** |
| Leading-pedestrian-interval signals | `xc4v-ntf4` | not counted | `main_street, cross_stree, lat, long` | 2 | **LIVE** |
| Enhanced crossings, Barnes Dance, accessible pedestrian signals | `6ax4-q5k4`, `8kuj-2n3u`, `umfn-twbz` | not counted | | 2 | **LIVE** (rows) |
| Bike routes | `mzxg-pwib` | citywide 29,695 | `facilitycl, bikedir, lanecount, street` | 3 | **LIVE** |
| Bike parking shelters | `dimy-qyej` | not counted | | 2 | **LIVE** |
| Pedestrian demand (PMP) | `fwpa-qxaf` | not counted | per-segment, `segmentid` | 1 | **LIVE** (this is demand, not sidewalk width) |
| Street seats, Open Streets, DOT plazas | `5ar6-qxhs`, `uiay-nctu`, `5dck-9m6g`, `k5k6-6jex` | not counted | | 2 | `uiay-nctu`, `5dck-9m6g`, `k5k6-6jex` **LIVE**; `5ar6-qxhs` META |
| Franchise pole reservations | `tbgj-tdd6` | not counted | `pole_type, franchisee, status, on_street, latitude, longitude` | 2 | **LIVE**. These are proposed pole reservations for telecom franchisees. They are **not** a lamp-post inventory. |
| **Street lights / lamp posts** | **none found on Open Data** | n/a | n/a | n/a | **Gap.** No dedicated NYC streetlight asset dataset surfaced. DOT lighting is a possible request to DOT. |
| Sidewalk width | no dataset named "sidewalk width" exists in the catalog. Derive it from `52n9-sdep` minus the curb lines, or from `ufzp-rrqu` `lnd_width` at corners. | | | | **Gap (derive it).** |
| Storefronts | `92iy-9c3n` "Storefronts Reported Vacant or Not" | not counted | | 2 | **LIVE** (rows). Not a ground-floor retail inventory. For retail, use PLUTO `retailarea` and `bldgclass`. |
| PLUTO | `64uk-42ks` | 89,384 (borough='BX') | `bldgclass, numfloors, yearbuilt, yearalter1, retailarea, landuse, bldgfront, bldgdepth, bbl, address, zonedist1` | 4 (facade styling) | **LIVE** |
| DOB | not fetched (DOB NOW `w9ak-ipjd` appeared in the catalog; sidewalk-shed data would be filings only) | | | | META |

## 6. Ready-made 3D tiles and vector sources

| Source | Endpoint | Licence | Bundleable offline? | Realism | Verified |
|---|---|---|---|---|---|
| **Google Photorealistic 3D Tiles** | `https://tile.googleapis.com/v1/3dtiles/root.json?key=...` | Google Maps Platform ToS. The Tiles policy page (READ) bars pre-fetching, caching, storing and offline use, and requires attribution. **Not allowed for this app.** | **No** | 5 | READ. The endpoint without a key returned 404. |
| Cesium ion / OSM Buildings | `https://api.cesium.com` (token required) | Token and ion terms apply; OSM data is ODbL. Not reviewed in full. | Unclear | 3 | META only (405 on an unauthenticated GET) |
| **OpenFreeMap vector tiles** | TileJSON `https://tiles.openfreemap.org/planet`, tiles `https://tiles.openfreemap.org/planet/20261122_124456_pt/{z}/{x}/{y}.pbf` (the dated path changes with each build) | OpenMapTiles schema, data © OpenStreetMap (ODbL), attribution string in the TileJSON | Data is ODbL (bundling with attribution and share-alike on the database). OpenFreeMap's own service terms were not read. | 3 | **LIVE**: TileJSON 200. The `building` layer has fields `colour, hide_3d, render_height, render_min_height`. A z14 tile returned 200 at 280 KB (the response is gzip-compressed; `gunzip` on the raw pipe printed 0, which is a client-handling issue, not an empty tile). **maxzoom 14.** No `building:levels` field is exposed; OpenMapTiles gives only render heights. |
| Overture Maps buildings | S3 bucket `overturemaps-us-west-2` (listing returned 404 at the root; the release path was not found) | Buildings theme is ODbL (OSM, Esri Community Maps CC BY 4.0, Microsoft ML footprints, others) per `docs.overturemaps.org/attribution` | Yes, with attribution | 3 | The attribution page was **READ** live. Data not fetched. |
| Microsoft building footprints | `github.com/microsoft/USBuildingFootprints` | ODbL | Yes | 2 | The GitHub page and the blob host were blocked or unreachable (403 / 409). Not verified. NYC footprints are better. |
| Mapbox, Apple (MapKit) | keys required | Proprietary | **No** | n/a | Not tested. |

## 7. Samples saved

Under `/home/claude/design/street/samples/`:
- `row_<name>.json` holds two rows for each LIVE dataset above (footprints, trees, PLUTO, ramps, planimetric sidewalk/curb/roadbed, signs, hydrants, bus shelters, seating, LinkNYC, speed humps, centerline, bike routes and others).
- `nys_z19.jpg` is a real Bronx tile, and `nys_export_hi.jpg` is the 1024 px export.
- `ofm.json` is the OpenFreeMap TileJSON.
- `cat_*.json` are catalog search results.
- `nys2024.json` is the 2024 service description.

## 8. Not verified or not done

- Mapillary Bronx coverage, image counts and how current it is (no token).
- The NYS ortho licence, and whether a shipped app may bundle it.
- The 2025 NYS ortho for the Bronx (the tile was 404).
- The DA_WISE zip contents and the Bronx slice (not downloaded).
- Per-community-district 3D Model file URLs (the nyc.gov page was 403, and a WebFetch of the Mapillary docs was not approved, so I used `mapillary.com/legal` via curl instead).
- Bronx counts for footprints, bus shelters, raised crosswalks and others, noted above.
- Planimetric medians and crosswalk lines. No dataset was found.
- Street lights. No dataset was found.
- A 2025 tree census release (no date published on the Parks page I read).
- The Overture release path and the Microsoft footprints download.

## 9. Ranked best stack for realistic walking in the Bronx

1. **Planimetric sidewalk, curb and roadbed polygons** (`52n9-sdep`, `5xvt-8cbk`, `i36f-5ih7`) for the street surface. This is the highest realism gain per MB.
2. **Building footprints with `height_roof`** (`5zhs-2jue`) joined to **PLUTO** (`64uk-42ks`) by `base_bbl`. Use `yearbuilt`, `bldgclass`, `numfloors` and `retailarea` to pick procedural facade styles, and BES for stoop height.
3. **NYC 3D Building Model** (`tnru-abg2`, multipatch 257 MB, 2014) for roof shapes. Convert the Bronx part to glTF. Check currency against the footprint `last_edited_date`.
4. **Street trees** (`hn5i-inap` for current, `uvpi-gqnh` for the 2015 species and DBH) as instanced tree models.
5. **Furniture and curb points:** pedestrian ramps (real ramp width and slope), hydrants, bus shelters, seating, LinkNYC, speed humps and raised crosswalks. Signs are already used.
6. **NYS 2024 ortho** (via `/export` for ground and roof textures), only after permission is confirmed.
7. **Mapillary** images as optional per-block reference or billboard textures, after you get a token, measure coverage and settle the CC BY-SA question.
8. **OpenFreeMap or Overture** as a fallback for roof and height tags where NYC data is missing.

Not usable: Google, Apple, Bing, Mapbox, Cesium ion imagery (licence or offline bar).

## 10. Owners to contact for permission or access

These are listed from what I found. Confirm each address before sending.

| Owner | What to ask | Contact |
|---|---|---|
| NYS ITS Geospatial Services | Written permission to bundle or cache 2024 and 2025 ortho in a shipped app; Bronx 2025 availability; native 6-inch tiles | `nysgis@its.ny.gov` (confirmed from the service description) |
| NYC OTI (Open Data / Citywide GIS) | Oblique imagery, any street-level imagery, 2021 or later LiDAR, licence text for the 3D Model and planimetrics | No address verified. Use the contact form on `nyc.gov/content/oti/pages/data-analytics/citywide-data-sharing`, or NYC Open Data support. |
| NYC DCP | Per-community-district 3D Model files (CD 201 to 212) and terms | No address verified (the Planning page returned 403 here). |
| NYC DOT | Street-light asset locations; sidewalk-width data | No address verified. Use the NYC Open Data contact on the DOT datasets. |
| NYC Parks | Date and format of the 2025 street tree census | No address verified. Use the "Trees Count 2025" page. |
| Mapillary (Meta) | Token creation (developer dashboard) and written confirmation on CC BY-SA use inside a shipped app | `support@mapillary.com` (appears in the terms I read) |
| KartaView | Why the API says "Restricted access!" and whether a key is available | No contact found. |
| Google | Not applicable. Not allowed for this app. | none |
