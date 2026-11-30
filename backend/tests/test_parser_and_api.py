import sqlite3
import sys
from datetime import date, datetime, timezone
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / "etl"))

import ingest_and_parse as etl  # noqa: E402


def mask(*days):
    return sum(1 << d for d in days)


@pytest.mark.parametrize("text,cat,days,start,end", [
    ("NO PARKING 11:30AM-1PM TUES & FRI (BROOM SYMBOL)", "ASP_STREET_CLEANING", mask(1, 4), 690, 780),
    ("NO STANDING 7AM-10AM MON THRU FRI", "NO_STANDING", mask(0, 1, 2, 3, 4), 420, 600),
    ("NO STOPPING ANYTIME", "NO_STOPPING", 127, 0, 1440),
    ("1 HR METERED PARKING 8AM-7PM EXCEPT SUNDAY", "METERED", mask(0, 1, 2, 3, 4, 5), 480, 1140),
    ("NO STANDING EXCEPT TRUCKS LOADING AND UNLOADING 7AM-7PM EXCEPT SUNDAY", "COMMERCIAL_LOADING_ONLY",
     mask(0, 1, 2, 3, 4, 5), 420, 1140),
    ("COMMERCIAL VEHICLES ONLY 7AM-7PM MON THRU SAT", "COMMERCIAL_LOADING_ONLY", mask(0, 1, 2, 3, 4, 5), 420, 1140),
    ("NO PARKING 8-6PM EXCEPT SAT & SUN", "NO_PARKING", mask(0, 1, 2, 3, 4), 480, 1080),
    ("NO PARKING 12AM-6AM", "NO_PARKING", 127, 0, 360),
    ("NO PARKING 10PM-MIDNIGHT", "NO_PARKING", 127, 1320, 1440),
])
def test_parse_sign_text(text, cat, days, start, end):
    p = etl.parse_sign_text(text)
    assert p is not None
    assert (p.category, p.days_mask, p.start_min, p.end_min) == (cat, days, start, end)


def test_stay_and_flags():
    p = etl.parse_sign_text("2 HR PARKING 8AM-7PM EXCEPT SUNDAY")
    assert p.category == "METERED" and p.max_stay_min == 120 and not p.is_paid
    p = etl.parse_sign_text("1/2 HR PARKING 9AM-5PM")
    assert p.max_stay_min == 30
    p = etl.parse_sign_text("NO PARKING 9AM-4PM SCHOOL DAYS")
    assert p.school_days_only
    p = etl.parse_sign_text("NO PARKING EXCEPT AUTHORIZED PRESS VEHICLES 6AM-6PM")
    assert "clergyPressOfficial" in p.permit_exempt


def test_unparseable_returns_none():
    assert etl.parse_sign_text("") is None
    assert etl.parse_sign_text("ONE WAY <---") is None


def test_priority_order():
    pr = etl.CATEGORY_PRIORITY
    order = ["NO_STOPPING", "NO_STANDING", "NO_PARKING", "COMMERCIAL_LOADING_ONLY", "METERED",
             "ASP_STREET_CLEANING", "UNRESTRICTED_7_DAY"]
    assert [pr[c] for c in order] == list(range(7))


@pytest.fixture(scope="module")
def pack(tmp_path_factory):
    out = tmp_path_factory.mktemp("packs")
    assert etl.main(["--borough", "B", "--fixture", "--out", str(out), "--manifest"]) == 0
    return out


def test_fixture_pack_contents(pack):
    con = sqlite3.connect(pack / "bronx_curbs_seed.db")
    n_seg = con.execute("SELECT COUNT(*) FROM curb_segments").fetchone()[0]
    n_rule = con.execute("SELECT COUNT(*) FROM sign_rules").fetchone()[0]
    assert n_seg == 28 and n_rule > 40
    # every segment pairs with an opposite curb
    assert con.execute("SELECT COUNT(*) FROM curb_segments WHERE opposite_segment_id IS NULL").fetchone()[0] == 0
    # hydrant clearance reduced usable length somewhere
    assert con.execute("SELECT COUNT(*) FROM curb_segments WHERE usable_curb_length_ft < length_ft").fetchone()[0] > 0
    assert con.execute("SELECT COUNT(*) FROM overlays WHERE kind IN ('IBZ','STADIUM')").fetchone()[0] == 3
    assert con.execute("SELECT COUNT(*) FROM curb_segments WHERE ace_routes IS NOT NULL").fetchone()[0] > 0


def test_holidays():
    from api.main import statutory_holidays, school_in_session
    h = statutory_holidays(2026)
    assert h[date(2026, 11, 26)]["type"] == "MAJOR"      # Thanksgiving
    assert h[date(2026, 12, 25)]["type"] == "MAJOR"
    assert h[date(2026, 5, 25)]["type"] == "ASP_ONLY"    # Memorial Day
    assert not school_in_session(date(2026, 7, 15), h)
    assert school_in_session(date(2026, 11, 30), h)
    assert not school_in_session(date(2026, 11, 28), h)  # Saturday


def test_api_endpoints(pack, monkeypatch):
    import api.main as m
    from fastapi.testclient import TestClient

    monkeypatch.setattr(m, "PACKS_DIR", pack)
    monkeypatch.setattr(m, "PULSE_DB", pack / "pulse.db")

    async def no_net_nws(_):
        return {"ok": False, "error": "offline", "snow_emergency_possible": False, "flood_warning": False, "alerts": []}

    async def no_net_games(_, __):
        return {"ok": False, "error": "offline", "games": []}

    monkeypatch.setattr(m, "fetch_nws", no_net_nws)
    monkeypatch.setattr(m, "fetch_yankee_games", no_net_games)

    with TestClient(m.app) as c:
        assert c.get("/healthz").json() == {"status": "ok"}
        mf = c.get("/v1/packs/manifest").json()
        assert mf["packs"][0]["boro_code"] == "B" and len(mf["packs"][0]["sha256"]) == 64
        r = c.get("/v1/packs/download/B")
        assert r.status_code == 200 and r.content[:15] == b"SQLite format 3"
        assert c.get("/v1/packs/download/M").status_code == 404
        assert c.get("/v1/packs/download/Z").status_code == 404
        d = c.get("/v1/curbs/delta", params={"boro": "B"}).json()
        assert len(d["upserts"]["curb_segments"]) == 28
        assert c.get("/v1/curbs/delta", params={"boro": "B", "since": "2999-01-01T00:00:00Z"}).json()["upserts"] == {}
        assert c.get("/v1/curbs/delta", params={"since": "garbage"}).status_code == 422
        o = c.get("/v1/status/overrides").json()
        assert {"asp", "school", "weather", "stadium"} <= set(o)
        assert c.post("/v1/pulse/departures", json={"segment_id": "abc123def456"}).status_code == 202
        assert c.post("/v1/pulse/departures", json={"segment_id": "bad id!"}).status_code == 422
        assert c.get("/v1/pulse/departures", params={"segment_id": "abc123def456"}).json()["departures"] == 1
