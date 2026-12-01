# Bronx CurbWatch walking view: graphics techniques playbook
Date: 2026-12-01. Target: Galaxy Z Fold 5 (SD 8 Gen 2, Adreno 740, 12 GB, 1812x2176 @120 Hz), other Android, iOS.
Verification key: [V] = fetched/confirmed this session (URL given); [K] = from author knowledge, not re-verified today, check before committing; [?] = uncertain.

## 0. Bottom line
Build a stylised-but-grounded procedural city (extruded real footprints + grammar facades + real curbs/sidewalks/trees/signs), lit by a real sun with soft shadows and a comfort-tuned tone map. Use Gaussian splats only for a few hero blocks, later. Do NOT try to be photoreal everywhere: at 7.6 in handheld, coherent lighting + clean geometry + good materials beats noisy photo-fusion. Rendering stack: Flutter shell + one embedded 3D engine (recommended: native Filament, fallback WebView three.js for fastest prototype).

## 1. Rendering stack (ranked for this project)
| Option | Fit | Cost on Fold 5 | Licence | Maturity | Effort |
|---|---|---|---|---|---|
| A. Flutter UI + native Filament view (platform view/texture) | Best PBR/IBL/shadows/SSAO/instancing on Vulkan+GLES, same engine on iOS (Metal) | Low-moderate; Adreno 740 handles it; Vulkan preferred | Apache-2.0 [K] | High (Google, used in shipped apps) | 4-6 wk to a walkable scene; Kotlin/Swift glue + Dart channel |
| B. Flutter UI + WebView three.js (or Babylon.js) | Fastest prototype; huge ecosystem (Spark splats, 3D Tiles loaders, SunCalc); portable to iOS | WebGL2 in Android WebView: ~20-40% slower than native, GC stalls, memory cap per tab [K]; thermal similar | three.js MIT, Babylon Apache-2.0 [K] | High | 1-2 wk prototype; ceiling lower |
| C. Unity / Godot embed | Best tooling, strong mobile renderer | +80-150 MB APK, embedding with Flutter is clumsy (flutter-unity-widget) [K]; Godot (MIT) lighter | Unity proprietary + runtime terms; Godot MIT [K] | High | 6-10 wk; heavier integration risk |
| D. MapLibre fill-extrusion / 3D | Already in the app; good for overview, bird's-eye | Very cheap | BSD-3 [K] | High | Done; but no street-level realism (flat-shaded extrusions, no facade detail), so use only as the zoomed-out mode |
| E. CesiumJS / 3D Tiles | Streaming + georeferencing | Heavier in WebView; designed for globe | Apache-2.0 [K] | High | Use the *format* (3D Tiles), maybe not the runtime |
| F. Flutter GPU / Flutter Scene (Impeller) | Dart-only, no native code | Unknown | BSD-3 [K] | "Early preview", no API stability, needs master channel, shader build depends on experimental Native Assets [V: https://flutter.googlesource.com/mirrors/flutter/+show/HEAD/docs/engine/impeller/Flutter-GPU.md] | Do NOT ship on it in 2026; revisit in 6-12 months |

Recommendation: prototype in B (days), commit to A for production if frame-time or memory targets fail in B. Keep the scene description (tiles + glTF + style JSON) engine-neutral so the swap is cheap. Impeller on Android uses Vulkan on modern devices [V: https://docs.flutter.dev/perf/impeller], so Flutter UI overhead is not a concern; the cost is the embedded view compositing (use texture-mode, not hybrid composition, for the 3D view [K]).

## 2. Building realism
Ranked by realism per effort.
1. **Footprint extrusion with real heights + roof shapes** (NYC 3D Building Model per community district and Planimetric buildings; open data) [V partial: https://www.nyc.gov/site/planning/data-maps/open-data/dwn-nyc-3d-model-download.page redirected, formats unverified, https://catalog.data.gov/dataset/3-d-building-model]. Cost: trivial. Gain: correct massing, which is 60% of "looks like the Bronx". Effort 1 wk.
2. **Grammar facade generator (CGA-style, own small rule engine in Dart/TS/Rust)**: split floors by height/floor-height (Bronx pre-war: 5-6 storey walk-ups ~3 m floors; 2-3 storey rowhouses), bays by width, window types by year built (PLUTO YearBuilt) and building class; brick palettes (red/tan/brown), stone base, cornice band, stoop at ground floor for rowhouses, storefront bay for mixed use (PLUTO land-use + ground-floor flag). Pure geometry and instancing; adds the single largest visual variety. Cost: cheap if windows are instanced or drawn through a facade shader (atlas of window/brick types, one draw call per building batch). Tools: no mature open runtime; Esri CityEngine (CGA) is proprietary, so author rules in-house; Procedural-building research (e.g. Muller et al.) is only for method [K]. Effort 3-4 wk. Risk: repetitive look; mitigate with per-building random seeds and per-lot variation of weathering.
3. **PBR materials with a small texture set**: brick, stone, concrete, asphalt, painted metal, glass. Use CC0 sources (ambientCG, Poly Haven, both CC0 [K]) packed as KTX2/Basis ORM+normal at 512-1024, tiling with world-space triplanar-free UVs, plus 2 detail normal maps and a low-frequency "dirt/grime" variation mask to break tiling. Cost: low; 40-80 MB VRAM total at 1K with mips. Effort 1-2 wk.
4. **Window lighting at dusk/night**: emissive mask per window with random on/off by hash(buildingId, windowId), warm/cool mix, capped intensity (eye comfort). Cost trivial. Effort 2-3 d.
5. **Parallax/normal on facades**: normal map yes; steep parallax occlusion only on the closest ~30 m (brick relief, window reveals); cheaper: model window reveals as real geometry via the grammar (inset quads). Skip POM on Adreno unless profiled; it eats fill rate at 1812x2176.
6. **Storefronts from ground-floor data**: PLUTO + DOF/DCWP business licences + MapPLUTO use; generate bays with glass, roll-down gate (closed state at night), awning (colour from palette, not from business logo), signage band with real business name set in a licensed font. Treat business name as data; do not copy logos. Effort 2 wk.
7. **Roof details**: parapets, bulkheads, **wooden water tanks (NYC signature)** on 6+ storey buildings (instanced, 3-4 variants, ~300 tris each), HVAC boxes, antennas. Seen only from below at a steep angle, so keep tiny LOD. Effort 3-5 d.
8. **Cornices and stoops**: extruded profile along facade top; stoop stairs + railings for rowhouses. Effort 1 wk.
9. **Fire escapes (NYC-specific)**: instanced module (platform + railing + ladder) tiled on walk-ups built 1900-1940 in the grammar, on street or rear facade depending on class; use alpha-tested railing texture on a simple mesh, not real bars. 0.5 wk. High recognition value.
10. **Graffiti-free signage / clean walls**: owner rule (eye comfort, legal safety). Keep all surfaces clean; weathering is soft staining only.

## 3. Street-level assets
- **Sidewalk/curb/road**: NYC Planimetric Database has sidewalk and curb layers [V: https://catalog.data.gov/dataset/nyc-planimetric-database-sidewalk, https://catalog.data.gov/dataset/nyc-planimetric-database-curbs]. Triangulate sidewalk polygons (earcut/CDT), extrude 15 cm curb with a chamfer, add slab-joint normal map (5 ft squares), tree pits, driveway cuts, curb ramps. Effort 2 wk. Gain: very high (this is what a walker sees).
- **Markings**: crosswalks (zebra/ladder), stop lines, lane lines as decals/baked into road texture with SDF-like AA; source: NYC Street Centerline + NYC DOT data [K]; if geometry missing, infer at intersections. Effort 1 wk.
- **Street lamps, hydrants, signs**: NYC Open Data has hydrants [K], street signs (DOT Sign dataset incl. parking-regulation signs, directly relevant to CurbWatch) [K]. Instance 3 lamp types (cobrahead, historic), hydrant (red/yellow), signposts with a *real text sign atlas* (render each sign face to a texture at build time; MUTCD/NYC fonts approximated with an open font; keep legible at 5 m). Effort 2 wk. Huge product value: the signs ARE the app.
- **Trees**: NYC Street Tree Census (species, DBH) [K]. Procedural trees via a few species archetypes (London plane, Honeylocust, Pin oak, Callery pear, Norway maple): mesh LOD0 (2-3 k tris), LOD1 ~600 tris, then crossed-billboard impostor beyond ~60 m. Leaves as alpha-to-coverage cards (MSAA) to avoid shimmer. Seasonal tint by date. Effort 2 wk. Tools: use own generator; Blender "Sapling" is GPL (generating assets from it is fine, but do not bundle code) [K]; Poly Haven tree assets CC0 [K].
- **Parked cars**: GPU instancing of 6-8 body types x 12 desaturated colours; **no plates, no logos**; real parking occupancy is not known, so stage only plausible ones and never imply a specific vehicle is at a real spot. 1 wk.
- **Pedestrians**: skip in v1 (uncanny valley, cost). If added: 6-10 faceless/low-detail silhouettes at distance, crowd shader with vertex-animation textures, density by time and zone. Effort 2 wk. Defer.
- **Misc**: bus shelters, benches, trash cans, scaffolding sheds (NYC Local Law 11; pull from DOB permits optionally), mailboxes, bollards. Each cheap and adds NYC identity.

## 4. Lighting and eye comfort
1. **Real sun**: SunCalc (BSD-2) or NOAA algorithm gives azimuth/elevation for lat/lon/time [K]. Drive directional light colour/intensity from elevation; clamp very low sun to avoid long, glaring shadows. Cost zero.
2. **Shadows**: cascaded shadow maps, 3 cascades, 1024-2048 each, PCF/VSM soft edges, only the nearest cascade at full rate; static baked AO into vertex colours/lightmap for buildings (offline). Filament ships CSM + VSM [K]. Adreno 740: ~1.5-3 ms at 2K target in my estimate [?]. Update shadows at 30 Hz when stationary-ish.
3. **AO**: GTAO (Intel XeGTAO method, MIT [K]) at half resolution + bilateral upsample; or Filament's SSAO. Baked AO in facade/building mesh gives most of the gain for free; run screen-space AO only on the ground/street. ~1 ms half res [?].
4. **IBL / sky**: Hosek-Wilkie or Preetham analytic sky [K] sampled into a small cubemap (64-128 px) + SH9 for ambient, regenerated only when time-of-day changes by >2 min. Cheap and removes the "CG ambient grey" look.
5. **Fog**: height + distance fog, colour from sky horizon, density tuned so far blocks fade (also hides LOD popping and tile edges). Cheap.
6. **Tone mapping**: ACES-fitted or AgX/Khronos PBR Neutral (Khronos Neutral is designed to keep base colours true [K]); exposure limited to a narrow band, with slow adaptation (time constant 1.5-3 s) to avoid pumping.
7. **Eye comfort (owner rule: easy on the eyes in any light)**: cap peak luminance (sun disc and specular highlights clamped, bloom intensity low and thresholded high), no pure white (#FFF) surfaces: clamp albedo to <=0.85 and sky bottom brightness; night mode warm and dim, window emissive subdued; low-contrast shadow floor (never crushed black: min ambient 8-12%); avoid high-frequency stripes/specular sparkle (mip + roughness clamping, specular AA); no flashing. Respect the system dark-mode and "extra dim"; provide 3 comfort presets (Standard/Soft/High-contrast) and an auto-ambient mode using the light sensor (optional) [K]. Test with WCAG contrast on sign text, not on scene.
8. **HDR-like local contrast**: cheap unsharp-mask local tone mapping at half res (+ gentle), optional. Only if the scene looks flat after steps 1-6.
9. **Anti-aliasing**: MSAA 4x on Adreno is efficient in tile-based rendering [K], plus FXAA on top; or render at 0.75-0.85 scale with a sharpening upsample (FSR 1/CAS, MIT, [K]) when thermally constrained.

## 5. Imagery fusion
- **Orthophoto ground texture**: NYC 2022/2024 orthos are public [K]; tile into 512 px mips, but photos have baked shadows and cars: use as low-saturation tint under procedural asphalt/concrete with detail normals (tiling 0.5 m asphalt, sidewalk slab). Ortho-only ground looks blurry at 1.7 m eye height (typical 0.15-0.3 m/pixel), so detail overlay is mandatory. Effort 1 wk.
- **Projective facade texturing from Mapillary**: Mapillary imagery is CC BY-SA 4.0 [K, verify at https://help.mapillary.com/hc/en-us/articles/115001770409], which creates share-alike obligations for derived imagery and attribution; get legal review before baking photos into shipped assets. Faces/plates are auto-blurred but blur is imperfect [K]. Technical path: OpenSfM (BSD-2, Mapillary's) or COLMAP poses -> project onto grammar facade quads -> pick best frontal view per facade -> rectify, remove occluders (cars, trees) via median across views -> atlas. Effort 6-10 wk, high failure rate in dense urban canyons. Recommended only for a handful of landmark facades or to *sample colours* (average brick hue, window pattern) that feed the grammar. That "photo-informed procedural" approach delivers ~70% of the benefit at ~10% of the risk.
- **Oblique image facade extraction**: needs licensed oblique imagery (Pictometry/Nearmap); not open [K]. Skip.
- **Atlas and seam blending**: pack to 4096 atlases, 2-px dilation + mip bleeding guard, Poisson/multiband blending at seams (offline, OpenCV Apache-2.0 [K]).

## 6. Gaussian splatting (hero blocks only)
Findings:
- **Spark** (World Labs): MIT; supports PLY (incl. compressed), SPZ, SPLAT, KSPLAT, SOG; targets WebGL2, "renders fast even on low-powered mobile" [V: https://github.com/sparkjsdev/spark]. Spark 2.0 announced as a streaming engine for huge 3D Gaussian worlds [V title: https://worldlabs.ai/blog/spark-2.0]; details of LOD not confirmed by me [?]. It is a three.js renderer, so it favours stack B.
- **SPZ** (Niantic, MIT [K]), roughly 10x smaller than PLY; **SOG** (PlayCanvas, MIT [K]) similar order and GPU-friendly; both are the delivery formats. A 1M-splat PLY is ~250 MB, in SPZ/SOG ~20-30 MB [K approximate].
- **Training tools and licences** (flag!): original Inria 3DGS code = non-commercial research licence, DO NOT USE in pipeline for shipped assets [K]; same for code derived from it (2DGS reference code [K]). **nerfstudio splatfacto + gsplat**: Apache-2.0 [K], OK. **Postshot** (Jawset): proprietary desktop app, licence terms per tier, read before commercial use [?]. **Luma, Polycam, Scaniverse**: apps/services; check each ToS regarding ownership and commercial use of exports [?]; Scaniverse is free and exports SPZ [K]. 
- **Capacity on Fold 5**: sorting-based renderers handle about 1-3 M visible splats at 30-60 fps in WebGL on flagship Android in my estimate [?, needs benchmark]; budget 1.0 M splats on screen at 60 fps, 2.5 M at 30 fps. Memory per splat ~32-48 B uncompressed on GPU => 1 M ~ 40 MB. Heat: sort + overdraw is fill-heavy; expect thermal throttling within ~10 min at max budget, so cap at 0.6-0.8 M for continuous use.
- **Hybrid**: render the procedural mesh city for everything, and place a splat only for a hero block (a landmark corner, ~60-100 m of street) with a soft fade portal at its edges and the mesh visible beyond; mask the sky and ground from the splat (replace ground with the mesh to avoid floaters under the camera). Effort 4-8 wk for the first block, 1-2 wk per later block.
- **Training from phone video or Mapillary sequences**: phone video 30-90 s walk along the street at slow pace, 4K, fixed exposure, with COLMAP poses, gives good results; Mapillary sequences are sparse and varied exposure, so results are poor and licence-encumbered (CC BY-SA); faces/plates will be in splats if captured by phone, so you must blur before training or mask out people/vehicles. Do not train on imagery of private interiors/people.
- **NeRF alternatives**: Instant-NGP is non-commercial NVIDIA licence [K]; no good mobile NeRF path; splats supersede.
- **Feed-forward reconstruction**: VGGT original is non-commercial; **VGGT-1B-Commercial** is gated with "commercial use except military applications" licence [V: https://huggingface.co/facebook/VGGT-1B-Commercial]. **DUSt3R/MASt3R are CC BY-NC-SA 4.0 (non-commercial)** [K; verify at their GitHub LICENSE]: avoid in shipped pipeline. Use VGGT-commercial only for poses/depth init, keep COLMAP as the primary.
- **Generative upscaling caveat**: diffusion upscalers invent text/signage/windows; never use on parking signs or street names; they can change a sign's meaning, which is a safety and liability problem for a parking app.

## 7. Photogrammetry
- **COLMAP**: BSD-3-Clause [K], safe. **OpenSfM**: BSD-2 [K], safe. **Meshroom/AliceVision**: MPL-2.0 [K], OK (file-level copyleft). **OpenMVS**: AGPL-3.0 [K], FLAG: only use offline with outputs, never link/ship, and outputs are generally not covered but get advice. **RealityCapture**: proprietary (Epic), free tier for small revenue [K, verify]; fine as an offline tool if licence terms hold.
- Reality check: street-level Mapillary SfM in a dense Bronx block gives sparse, noisy, view-limited meshes (parked cars, trees, traffic). Use SfM for camera poses and facade colour sampling, not for geometry.

## 8. Streaming, LOD, budgets
- **Tile pyramid**: 3D Tiles 1.1 (OGC) with glTF content, spatial refinement by distance [K]. Own simple quadtree at z16 (~600 m tiles at Bronx latitude) is enough; use 3D Tiles format so Cesium/others can read.
- **Compression**: glTF with meshopt (MIT) or Draco (Apache-2.0) and KTX2/Basis Universal (Apache-2.0) textures (ETC1S for albedo/normal-risky UASTC for normals) [K]. KTX2 transcodes to ASTC on Adreno. Meshopt decodes faster than Draco on mobile [K].
- **Instancing**: lamps, hydrants, trees, cars, fire escapes, tanks via instanced draws; target <800 draw calls and <1.5 M triangles on screen.
- **Culling**: frustum + tile-distance + a conservative occlusion approximation (hierarchical-Z reprojection only if needed; canyon streets already limit view). Indoors-of-block culling by street-segment cell (portal-ish) is easy for rows of buildings.
- **GPU memory budget** (of ~12 GB device, but app-allowed GPU+heap is far smaller; target <1.2 GB total app RSS, <600 MB GPU): textures 300 MB, geometry 120 MB, shadow/RT 80 MB, splat 60 MB.
- **Offline pack sizes for the Bronx** (my estimate, ~110 km2 land; ~90 k buildings [?]): buildings meshopt+KTX2 at LOD1 ~120-250 MB; street/sidewalk/curb geometry ~60-120 MB; trees+props instances ~15 MB; shared textures ~60 MB; ground ortho z19 at low JPEG/AVIF would be GB-scale, so use procedural ground with ortho tint at z17 (~150-300 MB). Total ~0.4-0.8 GB for whole borough; per-community-district downloadable packs (12 districts) of ~30-70 MB each is the right UX [?, all estimates need measuring].
- **Hero splats**: 25-40 MB each (SPZ/SOG).

## 9. Motion and gestures
- **Locomotion**: virtual joystick (left thumb) + drag-look (right), walking speed 1.4 m/s default, run 2.5 m/s, acceleration ramp 0.25 s, no head bob by default (optional "subtle bob" 2 cm / 1.8 Hz, off in reduce-motion). Fixed eye height 1.65 m (adjustable).
- **Tap-to-walk**: tap a ground point, auto-walk along sidewalk with spline smoothing, auto-stop at corners/crossings. Lowest sickness; make it the default.
- **Inertial look**: damped angular velocity (half-life ~120 ms), pitch clamp +/-60 deg, no roll.
- **Gyro/compass look-around**: opt-in toggle; use rotation vector sensor with low-pass filter and re-center button; magnetic noise near steel, so smooth. Not for unfolded tablet in tabletop posture; disable gyro there [K].
- **Snap-to-sign hops**: tap a sign in the list or on the map to move there in a 0.4 s ease with a short fade/dolly, then face the sign. Primary UX for the parking use-case.
- **Foldable postures**: Jetpack WindowManager (FoldingFeature, tabletop/book) to put the 3D view on the top half and sign/rule details on the bottom in tabletop [K]; Flutter's `dual_screen`/MediaQuery.displayFeatures [K].
- **Accessibility**: reduce-motion (system `animator_duration_scale`=0 / prefers-reduced-motion): switch to hop transitions instead of walking, disable bob/sway, instant fades; TalkBack/VoiceOver: expose a parallel list of signs/rules with text; descriptions of the current block; haptics: soft tick on crossing intersections, distinct pattern when entering a no-parking zone; large tap targets; control to lower speed; captions for any audio.

## 10. Living details (with reduce-motion path)
Slow tree sway (vertex shader, amplitude <2 cm at 0.1-0.3 Hz), flag flutter (only on flagpoles, low amplitude), traffic signal cycling (real NYC cycle ~60-90 s, no strobe), far traffic as instanced cars on spline lanes with 8-15 cars in view, bus every few minutes, pigeons (skip), steam from manholes (skip: looks gimmicky). Pedestrian-like motion at distance only, if at all. Reduce-motion: freeze all except traffic lights (static state shown), and cars become parked/paused. No flicker above 3 Hz anywhere; window lights never flicker.

## 11. Quality verification
- **Screenshot regression**: deterministic camera presets (20 spots x 4 times of day x 3 comfort presets), fixed seed, headless render on a Fold 5-class device farm (Firebase Test Lab / own device) and diff with SSIM/perceptual (pixelmatch/odiff MIT [K]) with tolerance; store goldens in git LFS. Flutter golden tests only cover the Flutter layer.
- **Frame-time budget**: 120 Hz = 8.3 ms, practical target 60 Hz (16.6 ms) walking, 30 Hz fallback; per-pass budgets: geometry 6 ms, shadows 2 ms, AO 1 ms, post 1.5 ms. Collect Android FrameMetrics / Perfetto; fail CI at p95 > 16.6 ms on the reference scene. Use Snapdragon Profiler / AGI (Android GPU Inspector) for Adreno counters [K].
- **Thermal governor**: Android `PowerManager.getCurrentThermalStatus()` and `getThermalHeadroom()` (API 30+) [K]; when headroom < 0.8 -> drop render scale 0.85, AO off; < 0.9 -> cap 45 fps, shadow res halved, hero splat budget halved; severe -> 30 fps + minimal. Hysteresis 30 s so the image doesn't visibly oscillate. iOS: `ProcessInfo.thermalState`. Also respect Battery Saver (cap 60 Hz and 0.75 scale).
- Comfort test: record luminance histogram per scene and assert no more than 2% pixels > 0.95 luma and no more than 3% < 0.02 (tunable).

## 12. Top 15 things to do, in order
| # | Do | Realism gain | Cost (perf) | Risk |
|---|---|---|---|---|
| 1 | Prototype in WebView three.js with real footprints extruded + sun + sky (stack B) | Med | Low | Low |
| 2 | Sidewalk/curb/road geometry from Planimetric data + slab/asphalt detail normals | Very high | Low | Low |
| 3 | Real sun (SunCalc), analytic sky + SH ambient, fog, comfort tone map | Very high | Low | Low |
| 4 | Real parking-sign meshes with legible text atlas (instanced) | High (product-critical) | Low | Low |
| 5 | Grammar facade generator v1 (floors/bays/windows/cornice/base) from PLUTO | Very high | Low-Med | Med (repetition) |
| 6 | PBR material set (CC0), KTX2, grime variation | High | Low | Low |
| 7 | Baked vertex AO on buildings + CSM soft shadows near field | High | Med | Low |
| 8 | Trees from Street Tree Census with LOD + impostors | High | Med | Low |
| 9 | Street furniture: lamps, hydrants, crosswalks, markings | High | Low | Low |
| 10 | Thermal governor + frame-time CI + comfort presets/reduce-motion | Enables everything | None | Low |
| 11 | NYC identity kit: fire escapes, water tanks, stoops, storefront bays, awnings | High | Low | Low |
| 12 | Tile pyramid + meshopt/KTX2 + per-district offline packs | Enables scale | Low | Med |
| 13 | Move to native Filament if B misses 60 fps / memory | Med-High | Neutral | Med (integration) |
| 14 | Parked car instances (no plates) and distant traffic | Med | Low | Low |
| 15 | One hero-block splat (SPZ/SOG) with mesh fallback, own captured, commercial-safe training (gsplat) | High on one block | High | High |

## 13. What NOT to do
- **Legal/licences**: no GPL/AGPL/NC code in the shipped binary: OpenMVS (AGPL), Inria 3DGS and 2DGS reference code (non-commercial), DUSt3R/MASt3R (CC BY-NC-SA), original VGGT and Instant-NGP (non-commercial), Blender Sapling addon code (GPL; its outputs are fine). Check VGGT-Commercial's military-use exclusion [V]. Check each Postshot/Luma/Polycam/Scaniverse term before using exports.
- **Imagery**: Do not bake Mapillary photos into redistributed assets without a CC BY-SA review; do not scrape Google Street View/Apple Look Around (ToS); do not use Google 3D Tiles for offline packs (ToS forbids caching/offline) [K, verify].
- **Privacy**: no faces or licence plates in any asset, splat or texture; blur *before* training, mask people and vehicles, re-check outputs; don't depict a real car at a real spot or imply real-time occupancy; do not capture private interiors/windows.
- **Accuracy/safety**: never generatively upscale or "fix" signage text; render signs from source data; show "illustrative" disclaimers for procedural facades; don't imply procedural storefronts are the real shops.
- **Uncanny valley**: no detailed pedestrians or faces; no photoreal textures on obviously fake geometry; stylise consistently.
- **Comfort**: no HDR specular glare or pure-white surfaces, no bloom blowouts, no flashing lights, no screen shake, no forced head bob, no camera roll, no sudden exposure jumps, no rapid FOV change, no sub-30 fps; don't ship a non-optional gyro-look.
- **Engineering**: don't build on Flutter GPU for production in 2026 [V early preview]; don't load full-borough meshes (stream per tile); don't run SSAO/shadows/splats all at max with no thermal governor; don't use Unity just for novelty.

## 14. Sources
- https://flutter.googlesource.com/mirrors/flutter/+show/HEAD/docs/engine/impeller/Flutter-GPU.md [V]
- https://docs.flutter.dev/perf/impeller [search result only]
- https://github.com/sparkjsdev/spark [V: MIT, formats]
- https://worldlabs.ai/blog/spark-2.0 [title/search only]
- https://huggingface.co/facebook/VGGT-1B-Commercial [V: gated, commercial except military]
- https://catalog.data.gov/dataset/nyc-planimetric-database-sidewalk and .../nyc-planimetric-database-curbs, https://catalog.data.gov/dataset/3-d-building-model [search results; contents not fetched]
- All [K] items (licences of Filament, three.js, COLMAP, OpenMVS, DUSt3R etc., NYC datasets, Android thermal APIs, size/perf numbers) are not verified today: confirm at each project's LICENSE file before adoption. Performance and size numbers are estimates, so benchmark on a real Fold 5.
