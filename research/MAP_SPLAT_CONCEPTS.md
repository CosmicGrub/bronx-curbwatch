# Bronx CurbWatch: Map, Satellite and Gaussian Splatting Concepts

Findings from the cartography, design and graphics teams, tempered for the Galaxy Z Fold 5. Nothing here is built yet and nothing is device-tested.

## 1. Bottom line

- **Satellite and Hybrid are worth building now.** The design is complete. The one blocker is legal: pick a tile source we are allowed to ship.
- **Gaussian splatting has two faces.** The 2D / statistical face (Gaussian kernels on the street network, with uncertainty) improves the product. The 3D scene face is mostly showpiece, with one real use: block-level evidence for disputes.
- **The verdict is a rules problem, not a rendering problem.** Every idea below is labelled by whether it can ever change a verdict. Only the statistical ideas touch likelihood, never legality.
- **The map has real defects worth fixing first.** A blank offline map, white-on-white buttons in Light theme, and dots painted under kerb layers.

## 2. The Fold 5 envelope

- **Chip:** Snapdragon 8 Gen 2 for Galaxy, Adreno 740 GPU, 12 GB RAM, UFS 4.0. Vulkan 1.3 and OpenGL ES 3.2 per Qualcomm. Samsung's shipped driver version is not verified.
- **Inner screen:** 7.6 in, 1812x2176, 120 Hz. **Cover screen:** 6.2 in, 904x2316, 120 Hz.
- **Heat:** Samsung rates 0 to 35 C. A sunlit car dashboard will make the phone dim, slow and pause charging. No sustained-GPU curve for the Fold 5 exists in the sources. Govern load with Android's thermal-headroom API.
- **Splat budget (inference, no Adreno 740 measurement exists):** about 0.5 M visible splats sustained natively, 1 to 2 M in short bursts, 0.3 to 0.5 M in a WebView. Cap at 30 fps, render on demand, never while driving.
- **Foldable:** use Jetpack WindowManager postures. The inner screen is the natural place for side-by-side map and detail; tabletop posture suits a "review this block" view.

## 3. Satellite, Hybrid and Street

- **Setting:** new Street / Satellite / Hybrid choice, default Street, stored like the walk-speed setting.
- **Switching:** generated inline style, applied after load, with the existing style-loaded hook rebuilding kerbs and transit. Satellite ignores day/night and can dim at night without a reload.
- **One Map button** opens a sheet with map type, view and theme. No seventh mini-button.
- **Contrast on imagery is not optional.** Measured on real tiles: verdict colours alone fail on 78 to 99 percent of pixels. A white ring fails on 31 to 48 percent, a dark ring on 11 to 25 percent. White plus dark together fail on none. So: dual-ring dots, kerb lines with white outer and dark inner casing, zone fills at lower opacity with dashed outlines.
- **Labels:** white text with a dark halo, road and place names only.

### Imagery source ranking

| Rank | Source | Resolution | Terms | Verdict |
|---|---|---|---|---|
| Default now | USGS ImageryOnly (NAIP) | about 1 m, tiles stop at zoom 16 | Public domain | Ship. Overzoom past 16. |
| Option | NYS ITS orthoimagery 2024 | about 12 in, to zoom 19 | No published licence or rate limit | Email nysgis@its.ny.gov first. |
| Dead | NYC maps.nyc.gov tiles | n/a | Moved behind an API portal | Do not use. Returns a placeholder image that looks like success. |
| Barred | Esri, Google, Bing, Planet, Maxar, EOX | n/a | Licence, caching or non-commercial limits | Do not ship. |

- **Online only in v1.** Bronx at zoom 14 to 17 is about 169 MB, above MapLibre's default tile cap, and no source documents bulk download.
- **Privacy:** the imagery host sees IP, viewed area and User-Agent. Default off, disclosure on first enable, generic User-Agent, cap zoom at 18, privacy-policy update.
- **Gap:** the map plugin has no tile-error event, so an automatic NYS-to-USGS fallback has no trigger. Ship one source per release, or a stacked fallback layer.

## 4. Map-system findings to fix first

- **M-01 (S1):** offline or failed style load leaves a blank map with no message. Add a watchdog chip: "Map pictures are not loading. Curbs and verdicts still work."
- **M-02 (S1):** Light-theme inactive buttons and the key are white on white.
- **M-03 (S2):** the Android plugin reverts the style after activity recreation and the app never resends it.
- **M-04 (S2):** kerb, transit and zone layers paint over the verdict dots.
- **M-05 (S2):** only the nearest 40 curbs within 300 m are drawn, and a missing dot reads as "no rule". Add a "Search this area" chip and a cap message.
- **M-06 (S2):** the attribution button is probably hidden behind the park button and search panel. One screenshot would confirm it.
- **M-07 to M-09 (S3):** all 18,592 transit vertices are re-sent on every session update, and the 24 fps pulse restarts after every camera stop.
- **Other S3:** fixed 14 m tap radius, no camera padding for the sheet, labels ignore app language, on-map verdict is colour only, location engine always on.

## 5. Gaussian splatting: the statistical face (recommended)

**The idea:** MapLibre's heatmap is already an additive Gaussian kernel, but it is round, sized in pixels and ignores the street network. Estimating on the network instead is more honest and fits the data we already have.

- **G-01 Network kernel likelihood on kerb lines.** Compute density per block face along the street network and draw it on the existing kerb layer. The app already has street axis direction for 9,695 of 12,104 segments, so kernels can be stretched along the street. Value: high. Verdict risk: none, if it only feeds the likelihood layer. Fold cost: negligible, precomputed offline.
- **G-02 Uncertainty you can see.** Show spot likelihood as a mean plus a spread (a Gaussian process, or a count model with intervals), drawn as soft edges or a hatch where we are unsure. Caveat from the team: today's likelihood weights are judgement calls with no observation stream, so smoothing only smooths the heuristic. Say so in the UI.
- **G-03 Enforcement-pressure map.** Ticket density per blockface, with the city's blockface ID as the join key, in the city's State Plane coordinates. Label it enforcement, not violations. Suppress small counts (the repo uses a minimum cell of 3; the data team suggests 10 for published counts).
- **G-04 Hotspot detection.** Getis-Ord style hotspots for illegal parking and ticketing, with crashes and 311 illegal-parking reports (475,087 Bronx reports since 2020) as extra signals.
- **G-05 Heatmap overview at low zoom.** A cheap MapLibre heatmap layer or clustering below zoom 15, with worst-verdict colour so one forbidden spot makes a cluster red-ringed.
- **G-06 Time-aware kernels.** Seasonality and hour-of-week curves layered into the likelihood scrub, so the "if I arrive at" slider moves the likelihood too.
- **G-07 Custom-layer splat shader.** Draw anisotropic Gaussian sprites in a MapLibre custom layer. Needs a plugin fork. Later, only if G-01 on kerb lines is not enough.

## 6. Gaussian splatting: the 3D face (honest assessment)

- **H-01 Block evidence capture (niche, real value).** On-demand: a user films a block, a server or desktop pipeline builds a splat, and the splat serves as dated evidence for a ticket dispute. Fold cost: viewing only. Training is not realistic on the phone. Caveats: geo-registration from phone GPS will not reach curb-level accuracy, and people and plates must be blurred before training.
- **H-02 Vector 3D context (recommended over splats).** Extruded building footprints give 3D context for about 10 MB for the whole Bronx (104,268 buildings, weekly updates, with roof heights). This delivers most of the "3D feel" at a fraction of the size and fits the existing tilt view.
- **H-03 Hero-block splat packs (showpiece).** A few hand-picked blocks as 4 to 15 MB packs viewed on a separate route, with the map paused. One block is about 0.45 to 1.8 M splats, or 3.6 to 29 MB compressed.
- **H-04 Street preview.** A full per-block offline pack is about 13 GB, and the whole Bronx would be 50 to 400 GB. Not shippable. Gimmick unless streamed, which breaks the app's no-new-hosts stance.
- **H-05 Splats inside the main map.** Needs native depth sharing with MapLibre via a plugin fork. High cost, low value.
- **H-06 On-device training.** Brush reportedly runs on Android, but with no benchmarks. Not realistic for the Fold 5 thermals.
- **H-07 Splats while driving.** Never. Distraction and heat.
- **H-08 Fold 5 showcase.** Inner screen: split view with the map on one side and a block's 3D view on the other. Cover screen: verdict only.

### Rendering options if we build any 3D

- **Fastest:** a WebView with the Spark renderer (MIT). Budget 0.3 to 0.5 M splats.
- **Best:** native Vulkan via splatkit (MIT, pre-alpha).
- **Do not** stack two platform views. Put splats on their own route.
- **Formats:** SPZ or SOG for delivery (about 10x to 20x smaller than raw PLY).
- **Licences to avoid:** the Inria reference code (non-commercial), OpenSplat (AGPL), LichtFeld Studio (GPL).

## 7. Data feeds, and the traps

- **Already in the app:** signs, hydrants, meters, permits, tickets (FY2023 to FY2027), closures, 311 status lookups, MTA/ACE, the ASP calendar.
- **New and worth adding:** building footprints, street trees (2015 census, 85,203 Bronx trees), crashes, traffic counts, the street-centerline blockface IDs, planimetric curbs.
- **Too big to ship:** the 2017 LiDAR (about 11 GB and 1.1 billion points for the Bronx). Use it offline to derive things such as curb heights, not as an asset.
- **Street-level photos:** Mapillary and KartaView are CC BY-SA 4.0, so a splat built from them must carry attribution and the same share-alike licence. Whether a trained splat counts as an adaptation needs a lawyer. Google Street View is forbidden.
- **Traps:**
  - The FY2027 ticket file has dates from 1972 to 2066.
  - County codes mix BX, Bronx and blank.
  - 7,162 Bronx crashes have no coordinates.
  - Four coordinate systems are in use.
  - Hydrants are 15,261 in city data versus 16,965 in the app pack, cause unknown.
  - Ticket files carry plates, which are private data.

## 8. Legal and privacy

- **Audio:** strip audio from any capture. Recording conversations you are not party to is a felony in New York.
- **People:** blur faces and plates before training. Do not use identifiable likenesses in marketing.
- **Network stance:** crowd upload of captures conflicts with the app's no-new-hosts, no-accounts stance. Keep capture local or owner-run.
- **App licence:** the repo has no LICENSE file yet, which blocks a clean read of share-alike and MIT/Apache dependencies.

## 9. Ranked build list

| # | Item | Value | Effort | Fold 5 cost | Can it change a verdict? |
|---|---|---|---|---|---|
| 1 | Fix M-01 to M-06 (blank map, Light theme, paint order, coverage, attribution) | Very high | S to M | None | No |
| 2 | Satellite and Hybrid with dual-ring contrast (USGS default) | High | M to L | Low, online tiles | No |
| 3 | G-01 network kernel likelihood on kerb lines | High | M | None, precomputed | No, likelihood only |
| 4 | G-02 uncertainty cues | High | M | None | No |
| 5 | H-02 vector 3D buildings in tilt view | Medium | M | Low | No |
| 6 | Map UX: camera padding, scale bar, compass, haptics, slop hit-testing | Medium | S each | None | No |
| 7 | G-03 and G-04 enforcement and hotspot layers | Medium | M to L | None | No |
| 8 | H-01 block evidence capture | Niche | L | View only | No |
| 9 | H-03 hero-block splat route | Showpiece | L | High, thermal-governed | No |
| 10 | H-04 to H-07 | Gimmick | XL | Very high | No |

## 10. Roadmap and what I need from you

1. **Now (no decisions needed):** the map defect fixes and the tile-error chip.
2. **After you decide:** Satellite and Hybrid. Send the NYS email, confirm the default-off toggle and its disclosure text, and confirm USGS as the default.
3. **Statistics track:** G-01 and G-02, starting with the offline job that builds blockface kernels from the existing ETL.
4. **3D track:** H-02 first. Only start H-01 or H-03 if you want a showpiece, and prove one block on the Fold 5 before committing.
5. **Redesign:** pick Dusk, Daylight or Signal in the Lab so the new map controls are built in the right look.

**Still unverified:** every on-phone behaviour, Adreno 740 splat speed, whether the attribution button is hidden, NYS imagery terms, OpenFreeMap rules for runtime layers and offline downloads, and the Mapillary and KartaView terms pages.

Source files: `MAP_IMAGERY.md`, `MAP_SYSTEMS_AUDIT.md`, `MAP_SATELLITE_DESIGN.md`, `GS_TECH_RESEARCH.md`, `GS_DATA_RESEARCH.md` in `/home/claude/design/`.
