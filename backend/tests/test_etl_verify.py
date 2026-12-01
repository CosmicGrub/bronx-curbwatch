import sys

import pytest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "etl"))
sys.path.insert(0, str(ROOT))

import ingest_and_parse as etl  # noqa: E402
import verify_pack  # noqa: E402
from api.pack_manifest_sync import build_manifest, write_manifest  # noqa: E402


def _build(tmp_path):
    d = etl.fixture_data("B")
    return etl.PackBuilder("B", tmp_path, "fixture-synthetic").build(
        d["signs"], d["hydrants"], d["meters"], d["permits"], d["links"], d["garages"], d["stops"], etl.build_overlays("B", None))


def test_verify_pack_gate(tmp_path):
    p = _build(tmp_path)
    assert verify_pack.verify(str(p), 10, 10, False) == []
    assert any("curb_segments" in x for x in verify_pack.verify(str(p), 10_000, 10, False))
    assert any("ticket_risk" in x for x in verify_pack.verify(str(p), 10, 10, True))     # fixture has no ticket-risk table
    bad = tmp_path / "bad.db"
    bad.write_bytes(b"not sqlite" * 100)
    assert verify_pack.verify(str(bad), 1, 1, False)
    assert verify_pack.main([str(p), "--min-segments", "10", "--min-rules", "10"]) == 0
    assert verify_pack.main([str(bad)]) == 1


def test_manifest_cli_matches_file_hash(tmp_path):
    import hashlib
    p = _build(tmp_path)
    out = write_manifest(tmp_path)
    import json
    m = json.loads(out.read_text())
    assert m["packs"][0]["sha256"] == hashlib.sha256(p.read_bytes()).hexdigest()
    assert m["packs"][0]["bytes"] == p.stat().st_size == build_manifest(tmp_path)["packs"][0]["bytes"]


def test_fetcher_raises_on_max_rows_instead_of_silently_truncating(monkeypatch):
    f = etl.Fetcher(None, page_size=10, max_rows=30)
    pages = []

    def fake_get(url, params):
        pages.append(params["$offset"])
        return [{"x": 1}] * 10                       # every page is full: the table is bigger than the ceiling

    monkeypatch.setattr(f, "_get", fake_get)
    with pytest.raises(etl.TruncatedFetchError, match="max_rows=30"):
        f.fetch("https://data.cityofnewyork.us/resource/abcd-efgh.json")
    assert pages == [0, 10, 20]
    # a table that fits exactly under the ceiling (short last page) is returned whole
    seq = iter([[{"x": 1}] * 10, [{"x": 1}] * 10, [{"x": 1}] * 3])
    monkeypatch.setattr(f, "_get", lambda url, params: next(seq))
    assert len(f.fetch("https://data.cityofnewyork.us/resource/abcd-efgh.json")) == 23


def test_fetch_borough_does_not_swallow_truncation(monkeypatch):
    f = etl.Fetcher(None, page_size=10, max_rows=10)
    monkeypatch.setattr(f, "_get", lambda url, params: [{"x": 1}] * 10)
    with pytest.raises(etl.TruncatedFetchError):
        f.fetch_borough("abcd-efgh", "B", ["borough in ({aliases})"])


# ---- pack validation (reusable by the app team) -------------------------------------------------------------------

def _copy(p, tmp_path, name="c.db"):
    import shutil
    q = tmp_path / name
    shutil.copy(p, q)
    return q


def _sql(path, *stmts):
    import sqlite3
    con = sqlite3.connect(path)
    for s in stmts:
        con.execute(s)
    con.commit()
    con.close()


def test_verify_constants_match_the_builder():
    assert verify_pack.SUPPORTED_SCHEMA_MAX == etl.SCHEMA_VERSION >= verify_pack.SUPPORTED_SCHEMA_MIN


def test_clean_fixture_pack_passes_all_checks(tmp_path):
    p = _build(tmp_path)
    assert verify_pack.verify(str(p), 10, 10, False, expect_boro="B") == []
    assert verify_pack.verify(str(p), 10, 10, False, quick=True) == []
    info = verify_pack.inspect_pack(str(p))
    assert info["integrity"] == "ok" and info["rows"]["curb_segments"] > 10 and info["orphan_rules"] == 0


def test_schema_version_window(tmp_path):
    p = _build(tmp_path)
    _sql(p, "UPDATE meta SET value='99' WHERE key='schema_version'")
    assert any("schema_version=99" in x for x in verify_pack.verify(str(p), 1, 1, False))
    assert verify_pack.verify(str(p), 1, 1, False, max_schema=99) == []                    # an app that understands v99
    _sql(p, "UPDATE meta SET value='abc' WHERE key='schema_version'")
    assert any("not an integer" in x for x in verify_pack.verify(str(p), 1, 1, False))
    _sql(p, "DELETE FROM meta WHERE key='schema_version'")
    assert "meta.schema_version missing" in verify_pack.verify(str(p), 1, 1, False)


def test_built_at_rollback_future_and_garbage(tmp_path):
    import datetime as dt
    p = _build(tmp_path)
    built = verify_pack.inspect_pack(str(p))["meta"]["built_at"]
    assert verify_pack.verify(str(p), 1, 1, False, min_built_at=built) == []                # equal is fine
    newer = (dt.datetime.strptime(built, "%Y-%m-%dT%H:%M:%SZ") + dt.timedelta(seconds=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    assert any("older than" in x for x in verify_pack.verify(str(p), 1, 1, False, min_built_at=newer))
    _sql(p, "UPDATE meta SET value='2999-01-01T00:00:00Z' WHERE key='built_at'")
    assert any("in the future" in x for x in verify_pack.verify(str(p), 1, 1, False))
    _sql(p, "UPDATE meta SET value='yesterday' WHERE key='built_at'")
    assert any("not ISO-8601" in x for x in verify_pack.verify(str(p), 1, 1, False))


def test_wrong_borough(tmp_path):
    p = _build(tmp_path)
    assert any("expected" in x for x in verify_pack.verify(str(p), 1, 1, False, expect_boro="M"))
    _sql(p, "UPDATE meta SET value='X' WHERE key='boro_code'")
    assert any("not one of" in x for x in verify_pack.verify(str(p), 1, 1, False))


def test_missing_table_or_column(tmp_path):
    p = _build(tmp_path)
    _sql(p, "DROP TABLE hydrants")
    assert "table hydrants missing" in verify_pack.verify(str(p), 1, 1, False)
    (tmp_path / "x").mkdir()
    q = _build(tmp_path / "x")
    _sql(q, "ALTER TABLE sign_rules RENAME COLUMN raw_text TO txt")
    assert any("lacks column(s) raw_text" in x for x in verify_pack.verify(str(q), 1, 1, False))


def test_row_count_must_match_recorded_stats(tmp_path):
    p = _build(tmp_path)
    _sql(p, "DELETE FROM sign_rules WHERE rule_id IN (SELECT rule_id FROM sign_rules LIMIT 3)")
    probs = verify_pack.verify(str(p), 1, 1, False)
    assert any(x.startswith("sign_rules has") and "meta.stats says" in x for x in probs)
    assert verify_pack.verify(str(p), 1, 1, False, check_stats=False) == []


def test_orphan_rules_detected(tmp_path):
    p = _build(tmp_path)
    _sql(p, "DELETE FROM curb_segments WHERE segment_id IN (SELECT segment_id FROM curb_segments LIMIT 1)")
    assert any("reference a missing curb segment" in x for x in verify_pack.verify(str(p), 1, 1, False, check_stats=False))


def test_corrupt_file_fails_integrity_or_open(tmp_path):
    p = _build(tmp_path)
    raw = bytearray(p.read_bytes())
    for i in range(len(raw) // 2, len(raw) // 2 + 4096):       # trash the middle pages
        raw[i] = 0xFF
    bad = tmp_path / "corrupt.db"
    bad.write_bytes(bytes(raw))
    probs = verify_pack.verify(str(bad), 1, 1, False)
    assert probs and any(("integrity" in x) or ("unreadable" in x) or ("malformed" in x) for x in probs)
    trunc = tmp_path / "trunc.db"
    trunc.write_bytes(p.read_bytes()[: p.stat().st_size // 2])
    assert verify_pack.verify(str(trunc), 1, 1, False)
    assert verify_pack.verify(str(tmp_path / "does_not_exist.db"), 1, 1, False)


def test_manifest_cross_check(tmp_path):
    p = _build(tmp_path)
    m = build_manifest(tmp_path)["packs"][0]
    assert verify_pack.verify(str(p), 1, 1, False, manifest_entry=m) == []
    assert any("sha256" in x for x in verify_pack.verify(str(p), 1, 1, False, manifest_entry=dict(m, sha256="0" * 64)))
    assert any("bytes" in x for x in verify_pack.verify(str(p), 1, 1, False, manifest_entry=dict(m, bytes=1)))
    assert any("schema_version" in x for x in verify_pack.verify(str(p), 1, 1, False, manifest_entry=dict(m, schema_version=2)))
    assert any("built_at" in x for x in verify_pack.verify(str(p), 1, 1, False, manifest_entry=dict(m, built_at="2020-01-01T00:00:00Z")))
    mf = write_manifest(tmp_path)
    assert verify_pack.main([str(p), "--min-segments", "1", "--min-rules", "1", "--manifest", str(mf), "--asp-calendar", ""]) == 0
    import json
    doc = json.loads(mf.read_text())
    doc["packs"][0]["sha256"] = "f" * 64
    mf.write_text(json.dumps(doc))
    assert verify_pack.main([str(p), "--min-segments", "1", "--min-rules", "1", "--manifest", str(mf), "--asp-calendar", ""]) == 1


def test_cli_json_report_and_calendar_warning(tmp_path, capsys):
    import datetime as dt
    import json
    p = _build(tmp_path)
    cal = tmp_path / "cal.json"
    soon = (dt.date.today() + dt.timedelta(days=30)).isoformat()
    cal.write_text(json.dumps([{"date": soon, "name": "x", "type": "MAJOR"}]))
    rc = verify_pack.main([str(p), "--min-segments", "1", "--min-rules", "1", "--json", "--asp-calendar", str(cal)])
    cap = capsys.readouterr()
    rep = json.loads(cap.out)
    assert rc == 0 and rep["ok"] is True and rep["meta"]["boro_code"] == "B" and rep["rows"]["curb_segments"] > 0
    assert "WARN" in cap.err and "30 day(s) left" in cap.err and rep["warnings"]       # warns, does not fail
    cal.write_text(json.dumps([{"date": (dt.date.today() + dt.timedelta(days=400)).isoformat(), "name": "x", "type": "MAJOR"}]))
    assert verify_pack.calendar_warning(str(cal)) is None
    assert verify_pack.calendar_days_left(str(tmp_path / "none.json")) is None
    assert "ended" in verify_pack.calendar_warning(str(cal), dt.date.today() + dt.timedelta(days=500))


def test_shipped_pack_and_calendar_pass_when_present():
    asset = ROOT.parent / "mobile" / "assets" / "db" / "bronx_curbs_seed.db"
    if not asset.exists():
        pytest.skip("app asset not present")
    assert verify_pack.verify(str(asset), 6000, 25000, True, expect_boro="B", quick=True) == []
