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
        for q in ({"boro": "B"}, {"boro": "B", "since": "2999-01-01T00:00:00Z"}, {"since": "garbage"}):
            r = c.get("/v1/curbs/delta", params=q)       # delta sync is unsupported: honest 501, never fake data
            assert r.status_code == 501 and r.json()["supported"] is False and "full pack" in r.json()["detail"]
            assert r.json()["use"] == "/v1/packs/manifest" and "upserts" not in r.json()
        o = c.get("/v1/status/overrides").json()
        assert {"asp", "school", "weather", "stadium"} <= set(o)
        assert isinstance(o["serial"], int) and o["valid_until"] > o["generated_at"]
        assert "signature" not in o                      # no key configured -> unsigned, as before
        assert c.post("/v1/pulse/departures", json={"segment_id": "abc123def456"}).status_code == 202
        assert c.post("/v1/pulse/departures", json={"segment_id": "bad id!"}).status_code == 422
        assert c.get("/v1/pulse/departures", params={"segment_id": "abc123def456"}).json() == {
            "segment_id": "abc123def456", "window_minutes": 30, "departures": 0, "below_threshold": True}   # 1 < k floor


def test_hmp_metered_parking_and_supersedes_stripped():
    p = etl.parse_sign_text("2 HMP 8AM-7PM EXCEPT SUNDAY <-> (SUPERSEDES R7-128RB)")
    assert p.category == "METERED" and p.max_stay_min == 120 and p.is_paid
    assert (p.start_min, p.end_min) == (8 * 60, 19 * 60)
    assert p.days_mask == 0b0111111  # Mon-Sat


def test_multi_window_sign_makes_two_rules():
    rules = etl.parse_sign_rules("2 HMP MONDAY-FRIDAY 4PM-7PM SATURDAY 8AM-7PM -->")
    assert len(rules) == 2
    weekday, sat = rules
    assert weekday.days_mask == 0b0011111 and (weekday.start_min, weekday.end_min) == (16 * 60, 19 * 60)
    assert sat.days_mask == 0b0100000 and (sat.start_min, sat.end_min) == (8 * 60, 19 * 60)


def test_days_after_time_layout():
    rules = etl.parse_sign_rules("NO PARKING 8AM-9AM MON THURS 11:30AM-1PM TUES")
    assert len(rules) == 2
    assert rules[0].days_mask == (1 << 0) | (1 << 3) and rules[0].start_min == 480
    assert rules[1].days_mask == 1 << 1 and rules[1].start_min == 11 * 60 + 30


def test_reserved_and_taxi_zones():
    p = etl.parse_sign_text("STAR (SYMBOL) AVO DEPT OF EDUCATION SCHOOL DAYS 7AM-4PM <-> (SUPERSEDES PS-16E)")
    assert p.category == "NO_PARKING" and p.school_days_only and "clergyPressOfficial" in p.permit_exempt
    assert etl.parse_sign_text("CROSS (SYMBOL) AMBULANCE ONLY -->").category == "NO_PARKING"
    assert etl.parse_sign_text("TAXI HAILING (SYMBOL) TAXI STAND -->").category == "NO_STANDING"


def test_non_regulatory_signs_ignored():
    for t in ["LOCAL MTA BUS ROUTE PANEL (TEXT TO BE MODIFIED AS REQUESTED)", "PAY-BY-CELL LOCATOR NUMBER",
              "BACK IN ANGLE PARKING ONLY <-> (SUPERSEDES SP-7D)", "Description Not Available", "SHARED E-SCOOTER PARKING SIGN"]:
        assert etl.parse_sign_rules(t) == [], t


def test_community_reports(pack, monkeypatch):
    import api.main as m
    from fastapi.testclient import TestClient

    monkeypatch.setattr(m, "PACKS_DIR", pack)
    monkeypatch.setattr(m, "PULSE_DB", pack / "reports.db")
    with TestClient(m.app) as c:
        seg = "abc123def456"
        assert c.post("/v1/reports", json={"segment_id": seg, "kind": "bogus", "reporter": "install-0001"}).status_code == 422
        for i in range(2):
            assert c.post("/v1/reports", json={"segment_id": seg, "kind": "hydrant_blocked", "reporter": f"install-000{i}"}).status_code == 202
        # duplicate vote from the same install does not count twice
        c.post("/v1/reports", json={"segment_id": seg, "kind": "hydrant_blocked", "reporter": "install-0000"})
        r = c.get("/v1/reports", params={"segment_id": seg}).json()
        assert r["confirmed"] == [] and r["pending"] is True
        for i in (2, 3):
            c.post("/v1/reports", json={"segment_id": seg, "kind": "hydrant_blocked", "reporter": f"install-000{i}"})
        r = c.get("/v1/reports", params={"segment_id": seg}).json()
        assert r["confirmed"] == [], "4 reporters is still below k=5: nothing is published"
        c.post("/v1/reports", json={"segment_id": seg, "kind": "hydrant_blocked", "reporter": "install-0004"})
        r = c.get("/v1/reports", params={"segment_id": seg}).json()
        assert r["confirmed"][0]["kind"] == "hydrant_blocked" and r["confirmed"][0]["count"] == 5
        # rate limit
        for i in range(m.REPORT_DAILY_LIMIT + 1):
            resp = c.post("/v1/reports", json={"segment_id": f"seg{i:05d}", "kind": "sign_missing", "reporter": "spammer-0001"})
        assert resp.status_code == 429


def test_rule_wrong_kind_and_flagged_feed(pack, monkeypatch):
    import hashlib
    import sqlite3
    import time

    import api.main as m
    from fastapi.testclient import TestClient

    monkeypatch.setattr(m, "PACKS_DIR", pack)
    db = pack / "flagged.db"
    monkeypatch.setattr(m, "PULSE_DB", db)
    assert "rule_wrong" in m.REPORT_KINDS and len(m.REPORT_KINDS) == 5

    def post(c, seg, kind, who):
        return c.post("/v1/reports", json={"segment_id": seg, "kind": kind, "reporter": who}).status_code

    with TestClient(m.app) as c:
        H = {"Authorization": "Bearer test-admin-token"}
        flagged = lambda **kw: c.get("/v1/reports/flagged", headers=H, **kw)   # noqa: E731
        assert flagged().json()["segments"] == []
        # seg A: 5 distinct reporters across two flagged kinds (k-anonymity floor is 5) -> flagged
        for i in range(4):
            assert post(c, "segA0001", "rule_wrong", f"install-000{i}") == 202
        assert post(c, "segA0001", "sign_missing", "install-0004") == 202
        # seg B: only 2 distinct reporters even though 3 rows (one reporter votes two kinds) -> not flagged
        post(c, "segB0001", "rule_wrong", "install-0001")
        post(c, "segB0001", "sign_damaged", "install-0001")
        post(c, "segB0001", "sign_damaged", "install-0002")
        # seg B2: 4 reporters (one below k) -> not flagged
        for i in range(4):
            post(c, "segE0001", "rule_wrong", f"install-030{i}")
        # seg C: 5 reporters of a non-flagged kind -> not flagged
        for i in range(5):
            post(c, "segC0001", "curb_blocked", f"install-010{i}")
        # seg D: 5 reporters but all older than the 14-day window -> not flagged
        for i in range(5):
            post(c, "segD0001", "rule_wrong", f"install-020{i}")
        old = int(time.time()) - m.REPORT_TTL_S - 3600
        with sqlite3.connect(db) as con:
            con.execute("UPDATE reports SET created=? WHERE segment_id='segD0001'", (old,))
        r = flagged().json()
        assert [s["segment_id"] for s in r["segments"]] == ["segA0001"]
        a = r["segments"][0]
        # per-kind counts below k are suppressed (sign_missing has 1 reporter); rule_wrong has 4 < 5 as well
        assert a["reporters"] == 5 and a["by_kind"] == {}
        assert r["confirm_threshold"] == 5 and r["window_days"] == 14
        # no reporter identifiers leak (neither the raw id nor any hash of it)
        assert "install-0001" not in flagged().text
        assert hashlib.sha256(b"install-0001").hexdigest()[:32] not in flagged().text
        assert m.GUARD.reporter_hash("segA0001", "install-0001") not in flagged().text
        # public per-segment endpoint: no single kind here has 5 reporters (4 and 1), so nothing is published
        assert c.get("/v1/reports", params={"segment_id": "segA0001"}).json()["confirmed"] == []
        assert flagged(params={"limit": 0}).status_code == 422


def test_ticket_risk_helpers(tmp_path):
    import sqlite3
    from etl.add_ticket_risk import aggregate, assign_levels, normalize_street, to_hour, write_tables

    assert normalize_street("EB BRUCKNER BLVD @ W") == "BRUCKNER BLVD"
    assert normalize_street("East 153rd Street") == normalize_street("E 153 ST") == "E 153 ST"
    assert [to_hour("12", "A"), to_hour("12", "P"), to_hour("08", "A"), to_hour("03", "P"), to_hour("13", "A"), to_hour("xx", "A")] == [0, 12, 8, 15, None, None]
    streets = {"GRAND CONCOURSE": "GRAND CONCOURSE", "E 153 ST": "E 153 ST"}
    rows = [
        {"street_name": "Grand Concourse", "violation_code": "21", "hh": "08", "ap": "A", "n": "780"},
        {"street_name": "Grand Concourse", "violation_code": "36", "hh": "08", "ap": "A", "n": "999"},  # speed camera: excluded
        {"street_name": "Nowhere Rd", "violation_code": "21", "hh": "08", "ap": "A", "n": "5"},
        {"street_name": "E 153 ST", "violation_code": "40", "hh": "13", "ap": "P", "n": "2"},  # bad hour: dropped
    ]
    agg, matched, unmatched = aggregate(rows, streets)
    assert matched == 780 and unmatched == 5 and agg["GRAND CONCOURSE"][(21, 8)] == 780
    assert assign_levels({"a": 1, "b": 2, "c": 3, "d": 4, "e": 5}) == {"a": "low", "b": "low", "c": "typical", "d": "typical", "e": "high"}
    con = sqlite3.connect(tmp_path / "p.db")
    con.execute("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)")
    stats = write_tables(con, agg, {"GRAND CONCOURSE": 4}, "2026-07-01..2026-11-30", "pvqr-7yc4")
    assert stats == {"streets": 1, "cells": 1}
    assert con.execute("SELECT per_segment FROM street_risk").fetchone()[0] == 195.0
