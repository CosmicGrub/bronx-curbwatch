import sqlite3
import pytest

from etl.ingest_and_parse import MIN_AXIS_SPAN_FT, SCHEMA_SQL, bearing_deg, street_axis_deg

LAT, LNG = 40.85, -73.86
M_PER_DEG_LAT = 111_320.0


def _east(m):  # a point m metres east of the origin
    import math
    return (LAT, LNG + m / (M_PER_DEG_LAT * math.cos(math.radians(LAT))))


def _north(m):
    return (LAT + m / M_PER_DEG_LAT, LNG)


def test_east_west_street_is_about_90():
    ax = street_axis_deg([_east(0), _east(40), _east(15)])
    assert ax == pytest.approx(90.0, abs=1.0)


def test_north_south_street_is_about_0_or_180_never_both_senses():
    # direction has no travel sense: the same street reversed gives the same answer
    a = street_axis_deg([_north(0), _north(50)])
    b = street_axis_deg([_north(50), _north(0)])
    assert a == b
    assert a < 1.0 or a > 179.0 or a == 0.0 or a == pytest.approx(180.0, abs=1.0) or a == pytest.approx(0.0, abs=1.0)


def test_short_span_or_single_sign_is_none_not_a_guess():
    assert street_axis_deg([_east(0)]) is None
    assert street_axis_deg([]) is None
    short_m = (MIN_AXIS_SPAN_FT - 10) / 3.28084
    assert street_axis_deg([_east(0), _east(short_m)]) is None
    assert street_axis_deg([_east(0), _east((MIN_AXIS_SPAN_FT + 10) / 3.28084)]) is not None


def test_axis_is_not_the_cross_bearing():
    # bearing_deg() of the pack is across the street; the axis of an E-W block must differ from it by ~90 degrees
    across = bearing_deg(*_north(0), *_north(10))  # toward the opposite kerb, due north
    axis = street_axis_deg([_east(0), _east(60)])
    assert abs(((axis - across) + 180) % 180 - 90) < 2.0


def test_pack_schema_has_nullable_axis_column():
    con = sqlite3.connect(":memory:")
    con.executescript(SCHEMA_SQL)
    cols = {r[1]: r for r in con.execute("PRAGMA table_info(curb_segments)")}
    assert "axis_deg" in cols and cols["axis_deg"][3] == 0  # notnull = 0


def test_reuse_garages_loads_rows_from_an_existing_pack(tmp_path):
    from etl.ingest_and_parse import load_garages_from_pack
    p = tmp_path / "old.db"
    con = sqlite3.connect(p)
    con.executescript(SCHEMA_SQL)
    con.execute("INSERT INTO garages VALUES('g1','Big Garage','1 Main St',40.8,-73.9,7.0,1,120,'2026-12-01')")
    con.commit()
    con.close()
    rows = load_garages_from_pack(p)
    assert rows == [{"garage_id": "g1", "name": "Big Garage", "address": "1 Main St", "lat": 40.8, "lng": -73.9,
                     "max_height_ft": 7.0, "suv_surcharge": 1, "capacity": 120}]
