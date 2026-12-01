## Where the walking view stands

<section class="vs"><img src="file:///home/claude/design/real/shots/walk_before.png" style="height:5.4in"><img src="file:///home/claude/design/real/shots/walk_a.png" style="height:5.4in"><img src="file:///home/claude/design/real/shots/walk_b.png" style="height:5.4in"><img src="file:///home/claude/design/real/shots/walk_c.png" style="height:5.4in"></section>

Left: the first walk prototype. Next three: the upgraded one in overcast, indoor and dark-room looks. Everything is a prototype built on real Bronx data; nothing is in the app and nothing is device-tested.

- **Real:** building footprints and heights, street trees, curb signs with their real text, hydrants, the 2024 aerial photo on the ground, and a sun position worked out for the date and time you pick.
- **Procedural (illustrative):** brick and stone facades, windows, storefronts, cornices, lamp posts, tree shapes. Facades are styled from the building's year where known, with a repeated look and no photo of the real building.
- **Not Google quality, and not photographic.** Google and Apple street imagery cannot be used. Real street-level photos need a licence review (see below).

## What was added in this round

- Integer window bays per wall, a ground-floor storefront (some with roll-down gates), a cornice band, shaded base, year-based brick colours.
- Real sun and long winter shadows; sky that warms toward sunset and darkens at night; the time chips change both.
- Readable sign plates on the poles with the real sign text; street lamps; softer, darker multi-blob trees.
- Tap the ground to walk there; arrows or W A S D; prev/next sign hop; collision with buildings; a mini-map that turns with you and shows the curb colours.
- A compact answer panel while walking, with "Details and times" to expand.
- Eye-comfort rule applied: no flashing, off-white instead of white, tone-mapped, the glare-proof panel in sun.

## The most realistic walking map in the city: ranked list

| # | Do this | Realism | Cost on Fold 5 | Risk |
|---|---|---|---|---|
| 1 | Real sidewalk, curb, roadbed and crosswalk geometry from the city's planimetric layers, instead of the flat photo | Very high | Low | Low to med: live row API (ids 52n9-sdep sidewalk, 5xvt-8cbk curbs, i36f-5ih7 roadbed); needs a Bronx-only query and simplification |
| 2 | Real sun and analytic sky, soft shadows near the camera, baked ambient occlusion on buildings | Very high | Low to med | Low |
| 3 | Grammar-based facade generator driven by building year, class and floors (PLUTO), with PBR material sets | Very high | Low | Med: repetition; label "illustrative" |
| 4 | Legible real sign meshes from the sign data, never generated or "fixed" text | High, product-critical | Low | Low |
| 5 | Trees from the street-tree census with species-based shapes, level-of-detail and flat impostors for distance | High | Med | Low |
| 6 | Street furniture: lamps, hydrants, crosswalk and lane markings, curb ramps from the ramp dataset (widths, slopes) | High | Low | Low |
| 7 | NYC identity kit: stoops, fire escapes, water tanks, awnings, deli-style storefront bays | High | Low | Low |
| 8 | Use the aerial photo to sample colour for roofs and ground, not as a stretched texture | High | Low | Low |
| 9 | Thermal and frame-time governor; comfort presets; reduce-motion path | Enables the rest | None | Low |
| 10 | Tile pyramid, meshopt and KTX2 compression, per-district offline packs (about 30 to 70 MB each) | Enables scale | Low | Med |
| 11 | Instanced parked cars and distant traffic with no plates and no real-spot claims | Med | Low | Low |
| 12 | Photo fusion: project street-level photos onto facades where a licence allows (Mapillary is CC BY-SA, share-alike question for a lawyer) | High | Med | High: licence, faces, plates |
| 13 | Move from WebView three.js to native Filament if frame time or memory misses | Med to high | Neutral | Med |
| 14 | One or two hero-block Gaussian splats you capture yourself, with a mesh fallback | High on that block only | High | High |
| 15 | Feed-forward or photogrammetry reconstruction for hero blocks (commercial-safe tools only) | High on that block only | Offline cost | High: licences |

## Techniques you may not know, in plain words

- **Procedural facades (shape grammars):** rules that split a wall into floors and bays and place windows, doors and trim. One rule set can dress 100,000 buildings.
- **PBR materials with normal maps:** the surface reacts to light like brick, glass or paint instead of looking painted on.
- **Baked ambient occlusion:** pre-computed darkening in corners and under eaves; cheap and a big realism gain.
- **Cascaded shadow maps:** sharp shadows near you, softer ones far away.
- **Sky models (Preetham, Hosek-Wilkie):** a physically based sky colour from the sun's height, plus fog and a tone curve so nothing blows out.
- **Impostors:** flat pictures of trees and far buildings that turn to face you; massive cost saving.
- **Instancing and meshopt/KTX2:** draw thousands of copies of one lamp or car for the cost of one, and shrink meshes and textures for phones.
- **3D Tiles / tile pyramids:** load only the blocks around you.
- **Photogrammetry and structure-from-motion:** rebuild geometry from many photos. **Gaussian splatting:** a fuzzy cloud of coloured blobs that looks photographic from where it was captured; best for one hero block, heavy and awkward for a whole borough.
- **2D, 2.5D and 3D together:** flat satellite for orientation, extruded 2.5D for context, full 3D when you tap "street view". Switch with a short eased camera move, never a jump.

## Motion, gestures and comfort

- Tap to walk, drag to look, pinch to zoom the map, double-tap zoom, prev/next sign hops, snap-to-curb.
- Ease every move, no forced head bob, no camera roll, no sudden exposure change, no flashing. Gyro look-around only as an option.
- Fold 5: the inner screen shows the walk view beside the answer panel; tabletop posture suits reviewing a block.
- Small living details (gentle tree sway, traffic lights) only with a reduce-motion switch and a default that is still.

## What not to do

- No GPL, AGPL or non-commercial code in the shipped app (OpenMVS, the original Inria Gaussian splatting code, DUSt3R/MASt3R are all flagged).
- No Google, Apple or Bing street imagery, and no Google 3D Tiles for offline packs.
- No faces or licence plates in any texture or splat; never imply a real car at a real spot or real-time occupancy.
- Never regenerate or upscale sign text; render signs from the data.
- No photoreal pedestrians, and no full-borough meshes loaded at once.

## What was verified and what was not

- **Verified live (I re-checked):** the planimetric sidewalk (52n9-sdep), curb (5xvt-8cbk) and roadbed (i36f-5ih7) layers return real geometry rows; PLUTO (64uk-42ks); footprints, trees (85,203 in the Bronx) and pedestrian ramps (29,316 citywide, with widths, slopes, condition). NYS 2024 aerial (cached tiles stop at zoom 19, about 0.30 m per pixel; terms unconfirmed, contact nysgis@its.ny.gov).
- **Verified by the data team:** the city 3D Building Model is a 2014 citywide file (257 MB multipatch, 916 MB CityGML; headers only, not opened), LiDAR 2017 is about 180 GB, the elevation model 26.6 GB. No street-light, sidewalk-width, crosswalk-line or median datasets were found. No usable street-level photos: Mapillary needs a token and its coverage is unmeasured, KartaView is restricted, no city street-level program found.
- **Verified:** Mapillary's API needs an access token; the Flutter GPU API is early preview; Spark (splat renderer) is MIT.
- **From the research team's knowledge, not re-checked today:** most licences, all performance and pack-size numbers, Mapillary's CC BY-SA 4.0 terms. Check each licence file, and measure on a real Fold 5.
- **Not done:** any device test, any glare measurement, any contrast check on the walk view, opening the 3D Building Model, measuring Mapillary coverage. Full inventory: research/street/DATA_SOURCES.md.

## Next steps

1. Query the sidewalk, curb and roadbed layers for the Bronx and render real curbs and sidewalks (replacing the flat photo underfoot). Street lights and crosswalk lines have no dataset, so those stay procedural or come from the aerial photo.
2. Add PLUTO year, class and floors to the facade generator.
3. Email nysgis@its.ny.gov for imagery terms and ask opendata@mtahq.org about bundling terms (already open).
4. Decide whether to chase licensed street photos (Mapillary) or capture a hero block yourself.
5. Build a frame-time and thermal governor before adding more detail.
