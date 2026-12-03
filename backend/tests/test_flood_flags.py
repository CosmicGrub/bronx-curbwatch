import sqlite3

import pytest

pytest.importorskip("shapely")  # ETL-only dependency (requirements-dev.txt); the API image does not need it
from shapely.geometry import box  # noqa: E402

from etl import add_flood_flags as F  # noqa: E402


def _pack(tmp_path, segs):
    p = tmp_path / "p.db"
    con = sqlite3.connect(p)
    con.execute("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)")
    con.execute("CREATE TABLE curb_segments(segment_id TEXT PRIMARY KEY, lat REAL, lng REAL, bearing_deg REAL, length_ft REAL, flood_prone INTEGER NOT NULL DEFAULT 0)")
    con.executemany("INSERT INTO curb_segments(segment_id,lat,lng,bearing_deg,length_ft) VALUES(?,?,?,?,?)", segs)
    con.commit()
    con.close()
    return p


# A ponding area covering lat 40.8500..40.8510 and lng -73.9100..-73.9090.
POND = box(-73.9100, 40.8500, -73.9090, 40.8510)


def test_inside_is_flagged_outside_is_not():
    segs = [("in", 40.8505, -73.9095, 0, 200.0), ("out", 40.8600, -73.9095, 0, 200.0)]
    assert F.flag_segments(segs, [POND]) == {"in"}


def test_share_threshold():
    # A 400 ft north-south block (about 0.0011 deg) centred on the pond's north edge: half of it inside.
    seg = [("edge", 40.8510, -73.9095, 0, 400.0)]
    assert F.flag_segments(seg, [POND], min_share=0.4) == {"edge"}
    assert F.flag_segments(seg, [POND], min_share=0.6) == set()
    # A block that only clips the pond's corner stays unflagged at the default share.
    corner = [("corner", 40.8514, -73.9095, 0, 400.0)]
    assert F.flag_segments(corner, [POND]) == set()


def test_bearing_matters():
    # East-west block along the pond's north edge but just outside it: not flagged; rotated north-south through the pond: flagged.
    ew = [("ew", 40.8512, -73.9095, 90, 200.0)]
    ns = [("ns", 40.8512, -73.9095, 0, 400.0)]
    assert F.flag_segments(ew, [POND]) == set()
    assert F.flag_segments(ns, [POND], min_share=0.25) == {"ns"}


def test_no_polygons_flags_nothing():
    assert F.flag_segments([("a", 40.85, -73.91, 0, 100.0)], []) == set()


def test_apply_writes_flags_and_meta(tmp_path):
    p = _pack(tmp_path, [("in", 40.8505, -73.9095, 0, 200.0)] + [(f"o{i}", 40.9 + i * 0.001, -73.8, 0, 100.0) for i in range(9)])
    total, flagged = F.apply(p, [POND])
    assert (total, flagged) == (10, 1)
    con = sqlite3.connect(p)
    assert con.execute("SELECT flood_prone FROM curb_segments WHERE segment_id='in'").fetchone() == (1,)
    assert con.execute("SELECT SUM(flood_prone) FROM curb_segments").fetchone() == (1,)
    meta = dict(con.execute("SELECT key,value FROM meta"))
    assert "flood_flags_built_at" in meta and "9i7c-xyvv" in meta["flood_flags_source"]


def test_apply_refuses_empty_and_implausible(tmp_path):
    p = _pack(tmp_path, [("in", 40.8505, -73.9095, 0, 200.0), ("in2", 40.8503, -73.9093, 0, 200.0)])
    with pytest.raises(ValueError):
        F.apply(p, [])
    with pytest.raises(ValueError, match="implausible"):
        F.apply(p, [POND])  # every block flagged: refused


def test_rerun_clears_old_flags(tmp_path):
    p = _pack(tmp_path, [("in", 40.8505, -73.9095, 0, 200.0)] + [(f"o{i}", 40.9 + i * 0.001, -73.8, 0, 100.0) for i in range(9)])
    con = sqlite3.connect(p)
    con.execute("UPDATE curb_segments SET flood_prone=1 WHERE segment_id='o3'")
    con.commit(); con.close()
    F.apply(p, [POND])
    con = sqlite3.connect(p)
    assert con.execute("SELECT flood_prone FROM curb_segments WHERE segment_id='o3'").fetchone() == (0,)


def test_geojson_filters_categories():
    fc = {"features": [
        {"properties": {"Flooding_Category": 1}, "geometry": POND.__geo_interface__},
        {"properties": {"Flooding_Category": 9}, "geometry": POND.__geo_interface__},
        {"properties": {}, "geometry": POND.__geo_interface__},
    ]}
    assert len(F.polygons_from_geojson(fc)) == 1
