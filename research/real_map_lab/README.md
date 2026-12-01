# Real-data Map Lab (research prototype, not part of the app)

Self-contained HTML demo of satellite / hybrid / street / 3D / walk map modes on real data.
Nothing here ships in the app. Nothing is device-tested.

- `fetch.py` downloads NYS ITS 2024 ortho tiles into `tiles/` and open data into `data.json`.
- `build_real.py` inlines tiles + data + three.js r149 into `realmap.html`.
- `template.html` is the viewer source. `shot.sh` takes headless screenshots (swiftshader flags).
- `tiles/` is intentionally not committed: NYS imagery terms are unconfirmed (ask nysgis@its.ny.gov). Re-run `fetch.py`.
- Buildings/trees: NYC Open Data. Streets: OpenStreetMap contributors via OpenFreeMap.
