"""Fill `curb_segments.flood_prone` from the City's Stormwater Flood Map (moderate flood, current sea levels).

The pack builder leaves `flood_prone` at 0 for every block because it has no flood source, so the app's flood caution could never
fire. This tool sets it from the City's published modelled ponding areas (NYC Stormwater Flood Maps, collection 9i7c-xyvv; layer
"Moderate_Current_Sea_Levels", category 1 = ponding 4 in to under 1 ft, category 2 = 1 ft and deeper; modelled by Arcadis for the
Mayor's Office of Resiliency). It stores one flag per block, never a depth or a polygon.

A block is flagged when at least MIN_SHARE of its centre line (the pack stores each block's centre, bearing and length) lies inside
either ponding category. The flag only ever ADDS caution, and only while the National Weather Service has a flood warning active.

    python -m etl.add_flood_flags --pack ../mobile/assets/db/bronx_curbs_seed.db
        [--geojson FILE]   (offline: a GeoJSON FeatureCollection with Flooding_Category 1 or 2 per polygon; used by tests)
Exit codes: 0 ok, 1 refused (no polygons, or an implausible share of blocks flagged), 2 usage or local file error.
"""
from __future__ import annotations

import argparse
import json
import math
import sqlite3
import sys
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Iterable

from shapely.geometry import LineString, shape
from shapely.ops import unary_union
from shapely.prepared import prep

try:
    from . import ingest_and_parse as E
except ImportError:  # run from the etl folder
    import ingest_and_parse as E  # type: ignore[no-redef]

LAYER = "https://services2.arcgis.com/IsDCghZ73NgoYoz5/ArcGIS/rest/services/Moderate_Current_Sea_Levels/FeatureServer/0/query"
SOURCE_NOTE = "NYC Stormwater Flood Map, moderate flood, current sea levels (dataset collection 9i7c-xyvv)"
MIN_SHARE = 0.25          # share of the block's centre line that must lie in a modelled ponding area
MAX_FLAGGED_SHARE = 0.60  # refuse a result that flags most of the borough: that would be a bug, not a flood map
FT_PER_DEG_LAT = 364_000.0
SAMPLES = 21              # points along the centre line


def segment_line(lat: float, lng: float, bearing_deg: float, length_ft: float) -> list[tuple[float, float]]:
    """(lng, lat) points along a block's centre line, from its centre, bearing (clockwise from north) and length."""
    half = max(length_ft, 20.0) / 2.0
    br = math.radians(bearing_deg)
    dn, de = math.cos(br), math.sin(br)
    ft_per_deg_lng = FT_PER_DEG_LAT * math.cos(math.radians(lat))
    pts = []
    for k in range(SAMPLES):
        t = -half + (2 * half) * k / (SAMPLES - 1)
        pts.append((lng + (t * de) / ft_per_deg_lng, lat + (t * dn) / FT_PER_DEG_LAT))
    return pts


def flag_segments(segments: Iterable[tuple[str, float, float, float, float]], polygons: list, min_share: float = MIN_SHARE) -> set[str]:
    """segments: (segment_id, lat, lng, bearing_deg, length_ft). polygons: shapely geometries. Returns ids to flag."""
    if not polygons:
        return set()
    area = unary_union(polygons)
    pa = prep(area)
    out: set[str] = set()
    for sid, lat, lng, br, ln in segments:
        pts = segment_line(lat, lng, br, ln)
        line = LineString(pts)
        if not pa.intersects(line):
            continue
        inside = line.intersection(area).length / line.length if line.length > 0 else 0.0
        if inside >= min_share:
            out.add(sid)
    return out


def fetch_polygons() -> list:
    q = {"where": "1=1", "outFields": "Flooding_Category", "returnGeometry": "true", "outSR": "4326", "f": "geojson",
         "geometry": json.dumps({"xmin": -73.935, "ymin": 40.785, "xmax": -73.76, "ymax": 40.92, "spatialReference": {"wkid": 4326}}),
         "geometryType": "esriGeometryEnvelope", "inSR": "4326", "spatialRel": "esriSpatialRelIntersects",
         "maxAllowableOffset": "0.00002", "geometryPrecision": "6"}
    with urllib.request.urlopen(LAYER + "?" + urllib.parse.urlencode(q), timeout=110) as r:
        return polygons_from_geojson(json.loads(r.read()))


def polygons_from_geojson(fc: dict) -> list:
    out = []
    for f in fc.get("features", []):
        if (f.get("properties") or {}).get("Flooding_Category") in (1, 2):
            g = shape(f["geometry"])
            out.append(g if g.is_valid else g.buffer(0))
    return out


def apply(pack: Path, polygons: list, min_share: float = MIN_SHARE) -> tuple[int, int]:
    """Write the flags. Returns (segments in pack, segments flagged). Raises ValueError when refused."""
    con = sqlite3.connect(pack)
    try:
        segs = con.execute("SELECT segment_id, lat, lng, COALESCE(bearing_deg, 0), COALESCE(length_ft, 100) FROM curb_segments").fetchall()
        if not segs:
            raise ValueError("pack has no segments")
        if not polygons:
            raise ValueError("no flood polygons")
        flagged = flag_segments(segs, polygons, min_share)
        if len(flagged) / len(segs) > MAX_FLAGGED_SHARE:
            raise ValueError(f"{len(flagged)} of {len(segs)} segments flagged: implausible, refusing")
        con.execute("UPDATE curb_segments SET flood_prone = 0")
        con.executemany("UPDATE curb_segments SET flood_prone = 1 WHERE segment_id = ?", [(s,) for s in sorted(flagged)])
        con.execute("INSERT OR REPLACE INTO meta(key, value) VALUES('flood_flags_built_at', ?)", (E._now_iso(),))
        con.execute("INSERT OR REPLACE INTO meta(key, value) VALUES('flood_flags_source', ?)", (SOURCE_NOTE,))
        con.commit()
        con.execute("VACUUM")
        return len(segs), len(flagged)
    finally:
        con.close()


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Set flood_prone in a curb pack from the City's stormwater flood map")
    ap.add_argument("--pack", type=Path, required=True)
    ap.add_argument("--geojson", type=Path, default=None)
    args = ap.parse_args(argv)
    if not args.pack.exists():
        print(f"no such pack: {args.pack}", file=sys.stderr)
        return 2
    polys = polygons_from_geojson(json.loads(args.geojson.read_text())) if args.geojson else fetch_polygons()
    try:
        total, flagged = apply(args.pack, polys)
    except ValueError as e:
        print(f"refused: {e}", file=sys.stderr)
        return 1
    print(f"[flood] pack segments {total}, flagged {flagged} ({flagged / total:.1%})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
