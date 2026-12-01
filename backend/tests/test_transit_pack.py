"""Transit pack ETL: offline fixture build, exact schema, row invariants, pure-function tests."""
import datetime as dt
import json
import math
import sqlite3
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "etl"))

import build_transit_pack as tp  # noqa: E402

D = dt.date
EXPECTED = {
    "meta": ["key", "value"],
    "stations": ["complex_id", "name", "lat", "lng", "routes", "kind", "ada", "source"],
    "entrances": ["id", "complex_id", "lat", "lng", "entry", "exit", "etype"],
    "lines": ["route_id", "shape_id", "kind", "name", "coords"],
    "bus_stops": ["stop_id", "name", "lat", "lng", "routes"],
    "bus_lanes": ["segment_id", "street", "lat", "lng", "coords", "hours"],
    "ace_routes": ["route", "status", "start_date", "source"],
}
PK = {"meta": ["key"], "stations": ["complex_id"], "entrances": ["id"], "lines": ["route_id", "shape_id"], "bus_stops": ["stop_id"],
      "bus_lanes": ["segment_id", "lat", "lng"], "ace_routes": ["route"]}


@pytest.fixture(scope="module")
def db(tmp_path_factory):
    out = tmp_path_factory.mktemp("pack") / "bronx_transit.db"
    assert tp.main(["--fixture", "--out", str(out), "--today", "2026-12-01"]) == 0
    con = sqlite3.connect(str(out))
    yield con
    con.close()


def rows(con, sql):
    return con.execute(sql).fetchall()


def test_schema_exact(db):
    tables = {r[0] for r in rows(db, "select name from sqlite_master where type='table'")}
    assert tables == set(EXPECTED)
    for t, cols in EXPECTED.items():
        assert [r[1] for r in rows(db, f"pragma table_info({t})")] == cols, t
        pk = [r[1] for r in sorted(rows(db, f"pragma table_info({t})"), key=lambda r: r[5]) if r[5]]
        assert pk == PK[t], t


def test_indexes_present(db):
    idx = {r[0]: r[1] for r in rows(db, "select name, tbl_name from sqlite_master where type='index' and name not like 'sqlite_%'")}
    covered = set()
    for name, tbl in idx.items():
        cols = [r[2] for r in rows(db, f"pragma index_info({name})")]
        if cols == ["lat", "lng"]:
            covered.add(tbl)
    assert covered == {"stations", "entrances", "bus_stops", "bus_lanes"}


def test_meta(db):
    m = dict(rows(db, "select key, value from meta"))
    assert set(m) == {"rev", "built_utc", "sources", "note"}
    assert m["rev"].startswith("1-") and "-bronx-transit-" in m["rev"]
    dt.date.fromisoformat(m["rev"][-10:])
    src = json.loads(m["sources"])
    ids = {d["id"] for d in src["datasets"]}
    assert {"5f5g-n3cz", "i9wp-a4ja", "2ucp-7wg5", "bzwk-3hb4", "ycrg-ses3", "ki2b-sg5y", "gtfs_subway.zip", "gtfsmnr.zip"} <= ids
    assert src["counts"]["stations"] == rows(db, "select count(*) from stations")[0][0]


def test_nonempty_tables(db):
    for t in EXPECTED:
        assert rows(db, f"select count(*) from {t}")[0][0] > 0, t


def inside(lat, lng, box=tp.PBOX):
    return box[0] <= lat <= box[1] and box[2] <= lng <= box[3]


def test_points_inside_padded_box(db):
    for t in ("stations", "entrances", "bus_stops"):
        for lat, lng in rows(db, f"select lat, lng from {t}"):
            assert inside(lat, lng), (t, lat, lng)
    for (lat, lng) in rows(db, "select lat, lng from bus_lanes"):
        assert inside(lat, lng, tp.BOX)


def test_padded_station_kept_and_far_one_dropped(db):
    names = {r[0] for r in rows(db, "select name from stations")}
    assert "Padded St" in names and "Far Away" not in names


def test_station_invariants(db):
    for cid, name, routes, kind, ada in rows(db, "select complex_id, name, routes, kind, ada from stations"):
        assert name and kind in ("subway", "sir", "metro-north") and ada in (0, 1, 2)
        if kind in ("subway", "sir"):
            assert routes.split(), cid
    assert [r[0] for r in rows(db, "select ada from stations where kind='metro-north'")] == [0] * rows(db, "select count(*) from stations where kind='metro-north'")[0][0]
    # merged complex: routes from both constituent rows, partial ADA
    assert rows(db, "select routes, ada from stations where complex_id='10'") == [("4 5 6", 2)]
    assert rows(db, "select count(*) from stations where name like '%Yard%'")[0][0] == 0


def test_entrance_invariants(db):
    stations = {r[0] for r in rows(db, "select complex_id from stations")}
    got = rows(db, "select complex_id, entry, exit, etype from entrances")
    assert got and all(c in stations for c, *_ in got)
    assert all(e in (0, 1) and x in (0, 1) and (e or x) for _, e, x, _ in got)
    assert len(got) == 2  # duplicate row and out-of-box / orphan complexes removed


def test_no_duplicate_pks(db):
    for t, pk in PK.items():
        n = rows(db, f"select count(*) from {t}")[0][0]
        d = rows(db, f"select count(*) from (select distinct {', '.join(pk)} from {t})")[0][0]
        assert n == d, t


def test_lines_json_and_kinds(db):
    seen = set()
    for route, shape, kind, name, coords in rows(db, "select * from lines"):
        assert kind in ("subway", "bus-local", "bus-sbs", "bus-express", "metro-north")
        pts = json.loads(coords)
        assert len(pts) >= 2
        for lat, lng in pts:
            assert inside(lat, lng + 0.0, (tp.PBOX[0] - 1e-5, tp.PBOX[1] + 1e-5, tp.PBOX[2] - 1e-5, tp.PBOX[3] + 1e-5))
            assert round(lat, 5) == lat and round(lng, 5) == lng
        assert (route, coords) not in seen
        seen.add((route, coords))
    kinds = {r[0] for r in rows(db, "select distinct kind from lines")}
    assert kinds == {"subway", "bus-local", "bus-sbs", "bus-express", "metro-north"}


def test_line_clipped_into_several_rows(db):
    got = [r[0] for r in rows(db, "select shape_id from lines where route_id='Bx98-SBS' order by shape_id")]
    assert len(got) > 1 and got[0] == "SBS980001" and got[1] == "SBS980001~2"


def test_bus_rules(db):
    routes = {r[0] for r in rows(db, "select route_id from lines where kind like 'bus%'")}
    assert "Bx97" not in routes and "Bx96" not in routes  # school-only route, old bundle
    assert rows(db, "select routes from bus_stops where stop_id='S1'") == [("Bx98-SBS Bx99",)]
    assert rows(db, "select count(*) from bus_stops where stop_id in ('S2','S3')")[0][0] == 0
    for (r,) in rows(db, "select routes from bus_stops"):
        assert r.split() and set(r.split()) <= routes


def test_bus_lanes(db):
    got = {r[0]: r for r in rows(db, "select segment_id, street, lat, lng, coords, hours from bus_lanes")}
    assert set(got) == {"L1", "L2"}  # Manhattan lane out; duplicate midpoint merged
    assert got["L2"][5] == "" and got["L1"][5]
    for r in got.values():
        assert len(json.loads(r[4])) >= 2


def test_ace_rows_fixture(db):
    got = {r[0]: r[1:3] for r in rows(db, "select route, status, start_date from ace_routes")}
    assert got["Bx99"] == ("fining", "2024-06-20")
    assert got["Bx98-SBS"] == ("warning", "2026-10-20")
    assert got["BxM1"] == ("warning", "2027-01-05")
    assert got["BX55"][0] == "unknown" and got["BX56"] == ("unknown", "")
    assert "M15-SBS" not in got and "M15+" not in got
    assert all(s in ("fining", "warning", "unknown") for s, _ in got.values())


def test_offline_build_is_deterministic(tmp_path):
    a, b = tmp_path / "a.db", tmp_path / "b.db"
    tp.main(["--fixture", "--out", str(a), "--today", "2026-12-01"])
    tp.main(["--fixture", "--out", str(b), "--today", "2026-12-01"])
    for t in EXPECTED:
        if t == "meta":
            continue
        assert sqlite3.connect(str(a)).execute(f"select * from {t} order by 1,2").fetchall() == \
               sqlite3.connect(str(b)).execute(f"select * from {t} order by 1,2").fetchall()


# ------------------------------------------------------------------------------ pure functions
def mdist(a, b):
    kx = 111320 * math.cos(math.radians(a[0]))
    return math.hypot((a[1] - b[1]) * kx, (a[0] - b[0]) * 110540)


def test_dp_keeps_endpoints_and_removes_collinear():
    line = [(40.80 + i * 0.0001, -73.90) for i in range(50)]
    assert tp.douglas_peucker(line, 4) == [line[0], line[-1]]
    assert tp.douglas_peucker(line[:2], 4) == line[:2]
    assert tp.douglas_peucker([], 4) == []


def test_dp_tolerance_boundary():
    a, c = (40.80, -73.90), (40.80, -73.8985)
    bump_m = 3.0
    near = (40.80 + bump_m / 110540, -73.8992)
    far = (40.80 + 6.0 / 110540, -73.8992)
    assert tp.douglas_peucker([a, near, c], 4) == [a, c]
    assert tp.douglas_peucker([a, far, c], 4) == [a, far, c]


def test_dp_error_bound_on_random_walk():
    import random
    rnd = random.Random(7)
    pts, lat, lng = [], 40.85, -73.9
    for _ in range(400):
        lat += rnd.uniform(-0.0003, 0.0003)
        lng += rnd.uniform(-0.0003, 0.0003)
        pts.append((lat, lng))
    s = tp.douglas_peucker(pts, 4)
    assert len(s) < len(pts) and s[0] == pts[0] and s[-1] == pts[-1]
    xy = tp._project(pts)
    kept = [i for i, p in enumerate(pts) if p in set(s)]
    for i, j in zip(kept, kept[1:]):
        for k in range(i, j + 1):
            assert tp._seg_dist(xy[k], xy[i], xy[j]) <= 4.0 + 1e-6


def test_clip_polyline():
    inside_run = [(40.80, -73.90), (40.85, -73.85)]
    assert tp.clip_polyline(inside_run) == [inside_run]
    runs = tp.clip_polyline([(40.80, -74.10), (40.80, -73.90), (41.50, -73.90), (41.50, -73.80), (40.85, -73.80)])
    assert len(runs) == 2
    assert runs[0][0][1] == pytest.approx(tp.PBOX[2]) and runs[0][-1][0] == pytest.approx(tp.PBOX[1])
    assert tp.clip_polyline([(10, 10), (11, 11)]) == []


def test_join_parts():
    parts = [[[-73.9, 40.8], [-73.89, 40.8]], [[-73.89, 40.8], [-73.88, 40.81]], [[-73.5, 40.5], [-73.4, 40.5]]]
    runs = tp.join_parts(parts)
    assert len(runs) == 2 and len(runs[0]) == 3 and runs[0][0] == (40.8, -73.9)


def test_finish_coords_rounding():
    out = tp.finish_coords([(40.8000001, -73.9000004), (40.8000002, -73.9000003), (40.81, -73.91)])
    assert out == [[40.8, -73.9], [40.81, -73.91]]
    assert tp.finish_coords([(40.8, -73.9), (40.8, -73.9)]) is None


@pytest.mark.parametrize("impl,today,status", [
    (D(2026, 10, 2), D(2026, 12, 1), "fining"),      # exactly 60 days earlier: fines start today
    (D(2026, 10, 3), D(2026, 12, 1), "warning"),     # day 59 of the warning window
    (D(2026, 12, 1), D(2026, 12, 1), "warning"),     # starts today
    (D(2027, 1, 5), D(2026, 12, 1), "warning"),      # future
    (D(2024, 6, 20), D(2026, 12, 1), "fining"),
    (None, D(2026, 12, 1), "unknown"),
])
def test_ace_status_rule(impl, today, status):
    st, start = tp.ace_status(impl, today)
    assert st == status
    assert start == (impl.isoformat() if impl else "")


def test_ace_status_moves_with_the_clock():
    impl = D(2026, 12, 1)
    assert tp.ace_status(impl, D(2026, 12, 1))[0] == "warning"
    assert tp.ace_status(impl, D(2027, 1, 29))[0] == "warning"   # day 59
    assert tp.ace_status(impl, D(2027, 1, 30))[0] == "fining"    # day 60


def test_derive_ace_rows_prefers_ace_over_able_and_maps_names():
    rows_ = [{"route": "BX12+", "program": "ABLE", "implementation_date": "2022-11-18T00:00:00.000"},
             {"route": "BX12+", "program": "ACE", "implementation_date": "2024-06-20T00:00:00.000"},
             {"route": "BX12+", "program": "ACE", "implementation_date": "2025-01-01T00:00:00.000"},
             {"route": "B44+", "program": "ABLE", "implementation_date": "2019-10-30T00:00:00.000"},
             {"route": "", "program": "ACE", "implementation_date": "2024-06-20T00:00:00.000"}]
    out = {r[0]: r for r in tp.derive_ace_rows(rows_, D(2026, 12, 1), {"BX12+": "Bx12-SBS"})}
    assert out["Bx12-SBS"][1:3] == ("fining", "2024-06-20") and "BX12+" in out["Bx12-SBS"][3]
    assert out["B44+"][1] == "unknown" and out["B44+"][2] == "2019-10-30"
    assert len(out) == 2


def test_polyline_midpoint():
    mid = tp.polyline_midpoint([(40.80, -73.90), (40.80, -73.90), (40.82, -73.90)])
    assert mid == pytest.approx((40.81, -73.90))
