"""add_ticket_risk time bombs: fiscal-year dataset + window derived from the date, loud failures, no silent truncation."""
import datetime as dt
import json
import sqlite3
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "etl"))
sys.path.insert(0, str(ROOT))

import add_ticket_risk as tr  # noqa: E402

D = dt.date


def test_fiscal_year_boundaries():
    assert tr.fiscal_year(D(2026, 6, 30)) == 2026 and tr.fiscal_year(D(2026, 7, 1)) == 2027
    assert tr.fiscal_year(D(2027, 1, 1)) == 2027 and tr.fiscal_year(D(2027, 7, 1)) == 2028
    assert tr.fiscal_year_bounds(2027) == (D(2026, 7, 1), D(2027, 6, 30))


@pytest.mark.parametrize("today,start", [
    (D(2026, 12, 1), "2026-07-01"),      # 154 days into FY2027: plain fiscal-year-to-date (what the shipped pack used)
    (D(2027, 1, 2), "2026-07-01"),
    (D(2027, 6, 30), "2026-07-01"),
    (D(2027, 7, 2), "2027-02-03"),       # two days into FY2028: reach back 150 days, NOT a 2-day sample
    (D(2027, 11, 1), "2027-06-05"),      # still < 150 days into FY2028
    (D(2027, 12, 5), "2027-07-01"),
    (D(2028, 1, 2), "2027-07-01"),
])
def test_default_window_follows_the_clock(today, start):
    s, e = tr.default_window(today)
    assert s == start and e == today.isoformat()
    assert (today - D.fromisoformat(s)).days + 1 >= tr.MIN_WINDOW_DAYS


def test_july_2027_window_spans_two_datasets_not_a_stale_one():
    """The original bug: after 2027-07-01 the old code asked FY2027's dataset for a window starting July 2027."""
    s, e = tr.default_window(D(2027, 7, 2))
    assert s == "2027-02-03"
    plan = tr.datasets_for_window(s, e, tr.load_sources(), discover=lambda fy: "next-abcd")
    assert plan == [(2027, "pvqr-7yc4"), (2028, "next-abcd")]          # old FY still queried; the new one is looked up


def test_datasets_for_window_uses_table_then_catalog_then_fails_loudly():
    src = {2027: "pvqr-7yc4"}
    assert tr.datasets_for_window("2026-07-01", "2026-12-01", src) == [(2027, "pvqr-7yc4")]
    assert tr.datasets_for_window("2027-02-03", "2027-07-02", src, discover=lambda fy: "new1-abcd") == \
        [(2027, "pvqr-7yc4"), (2028, "new1-abcd")]
    with pytest.raises(tr.TicketRiskError, match="fiscal year 2028"):
        tr.datasets_for_window("2027-02-02", "2027-07-02", src, discover=lambda fy: None)


def test_discover_dataset_requires_exact_name_and_valid_id():
    def fake(url):
        return {"results": [{"resource": {"id": "aaaa-bbbb", "name": "Parking Violations Issued - Fiscal Year 2028 (draft)"}},
                            {"resource": {"id": "not an id", "name": "Parking Violations Issued - Fiscal Year 2028"}},
                            {"resource": {"id": "cccc-dddd", "name": "Parking Violations Issued - Fiscal Year 2028"}}]}
    assert tr.discover_dataset(2028, fetch=fake) == "cccc-dddd"
    assert tr.discover_dataset(2029, fetch=lambda u: {"results": []}) is None

    def boom(url):
        raise tr.TicketRiskError("down")
    assert tr.discover_dataset(2028, fetch=boom) is None


def test_shipped_sources_table_is_well_formed():
    src = tr.load_sources()
    assert src[2027] == "pvqr-7yc4" and len(src) >= 4
    assert all(len(v) == 9 and v[4] == "-" for v in src.values()) and len(set(src.values())) == len(src)


def test_check_coverage_flags_stale_and_empty():
    ok = lambda u: [{"mx": "2026-11-20T00:00:00.000"}]
    assert tr.check_coverage("pvqr-7yc4", "2026-07-01", "2026-12-01", fetch=ok) == "2026-11-20"
    with pytest.raises(tr.TicketRiskError, match="stale"):
        tr.check_coverage("pvqr-7yc4", "2026-07-01", "2026-12-01", fetch=lambda u: [{"mx": "2026-09-01T00:00:00.000"}])
    with pytest.raises(tr.TicketRiskError, match="no Bronx tickets"):
        tr.check_coverage("pvqr-7yc4", "2026-07-01", "2026-12-01", fetch=lambda u: [{}])


def test_fetch_rows_raises_instead_of_truncating(monkeypatch):
    monkeypatch.setattr(tr, "MAX_PAGES", 3)
    full = [{"street_name": "X", "violation_code": "21", "hh": "01", "ap": "A", "n": "1"}] * 50000
    monkeypatch.setattr(tr, "_http_json", lambda url: full)
    with pytest.raises(tr.TicketRiskError, match="truncated"):
        list(tr.fetch_rows("pvqr-7yc4", "2026-07-01", "2026-12-01"))
    monkeypatch.setattr(tr, "_http_json", lambda url: {"error": True, "message": "nope"})
    with pytest.raises(tr.TicketRiskError, match="unexpected response"):
        list(tr.fetch_rows("pvqr-7yc4", "2026-07-01", "2026-12-01"))
    pages = iter([full, [{"street_name": "X", "violation_code": "21", "hh": "01", "ap": "A", "n": "1"}]])
    monkeypatch.setattr(tr, "_http_json", lambda url: next(pages))
    assert len(list(tr.fetch_rows("pvqr-7yc4", "2026-07-01", "2026-12-01"))) == 50001      # a short last page ends it cleanly


# ---- main(): end to end with a tiny pack -------------------------------------------------------------------------

def _pack(tmp_path):
    p = tmp_path / "pack.db"
    con = sqlite3.connect(p)
    con.execute("CREATE TABLE curb_segments(street TEXT)")
    con.execute("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)")
    con.executemany("INSERT INTO curb_segments VALUES(?)", [("GRAND CONCOURSE",)] * 3 + [("E 153 ST",)])
    con.commit()
    con.close()
    return p


def _rows(n_good=10, n_bad=0):
    rows = [{"street_name": "GRAND CONCOURSE", "violation_code": "21", "hh": "09", "ap": "A", "n": str(n_good)}]
    if n_bad:
        rows.append({"street_name": "NO SUCH ST", "violation_code": "21", "hh": "09", "ap": "A", "n": str(n_bad)})
    return rows


def _run(tmp_path, rows, *extra, today=D(2026, 12, 1)):
    p = _pack(tmp_path) if not (tmp_path / "pack.db").exists() else tmp_path / "pack.db"
    f = tmp_path / "rows.json"
    f.write_text(json.dumps(rows))
    return tr.main(["--pack", str(p), "--rows-json", str(f), *extra], today=today), p


def _has_tables(p):
    con = sqlite3.connect(p)
    try:
        return con.execute("SELECT COUNT(*) FROM sqlite_master WHERE name='ticket_risk'").fetchone()[0] == 1
    finally:
        con.close()


def test_thin_data_fails_loudly_and_leaves_the_pack_untouched(tmp_path, capsys):
    rc, p = _run(tmp_path, _rows())
    err = capsys.readouterr().err
    assert rc == 1 and "FAIL" in err and "NOT modified" in err and "ticket-risk cells" in err
    assert not _has_tables(p)


def test_empty_response_fails(tmp_path, capsys):
    rc, p = _run(tmp_path, [])
    assert rc == 1 and "no tickets returned" in capsys.readouterr().err and not _has_tables(p)


def test_poor_street_match_fails(tmp_path, capsys):
    rc, p = _run(tmp_path, _rows(10, 1000), "--min-cells", "1", "--min-tickets", "1")
    assert rc == 1 and "matched a pack street" in capsys.readouterr().err and not _has_tables(p)


def test_good_data_passes_and_records_window_and_source(tmp_path):
    rc, p = _run(tmp_path, _rows(10, 2), "--min-cells", "1", "--min-tickets", "5")
    assert rc == 0 and _has_tables(p)
    con = sqlite3.connect(p)
    meta = dict(con.execute("SELECT key, value FROM meta"))
    assert meta["ticket_risk_window"] == "2026-07-01..2026-12-01"
    assert con.execute("SELECT n FROM ticket_risk").fetchone()[0] == 10


def test_allow_thin_downgrades_to_warning(tmp_path, capsys):
    rc, p = _run(tmp_path, _rows(), "--allow-thin")
    err = capsys.readouterr().err
    assert rc == 0 and "WARNING (--allow-thin)" in err and _has_tables(p)


def test_unknown_future_fiscal_year_is_a_clear_failure_not_a_stale_dataset(tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(tr, "discover_dataset", lambda fy, fetch=None: None)
    p = _pack(tmp_path)
    rc = tr.main(["--pack", str(p)], today=D(2030, 1, 15))          # no FY2030 id in the table, catalog finds nothing
    err = capsys.readouterr().err
    assert rc == 1 and "fiscal year 2030" in err and "ticket_sources.json" in err and not _has_tables(p)


def test_live_path_uses_derived_datasets_and_window(tmp_path, monkeypatch):
    seen = []
    monkeypatch.setattr(tr, "check_coverage", lambda ds, lo, hi, **k: seen.append(("cov", ds, lo, hi)) or hi)
    monkeypatch.setattr(tr, "fetch_rows", lambda ds, lo, hi, **k: seen.append(("rows", ds, lo, hi)) or iter(_rows(10)))
    monkeypatch.setattr(tr, "discover_dataset", lambda fy, fetch=None: "next-abcd" if fy == 2028 else None)
    p = _pack(tmp_path)
    rc = tr.main(["--pack", str(p), "--min-cells", "1", "--min-tickets", "1"], today=D(2027, 7, 2))
    assert rc == 0
    assert ("rows", "pvqr-7yc4", "2027-02-03", "2027-06-30") in seen          # old FY: clipped to its own year end
    assert ("rows", "next-abcd", "2027-07-01", "2027-07-02") in seen          # new FY dataset picked up automatically


def test_bad_arguments(tmp_path, capsys):
    p = _pack(tmp_path)
    assert tr.main(["--pack", str(p), "--from", "2026-12-02", "--to", "2026-12-01", "--rows-json", str(p)]) == 1
    assert tr.main(["--pack", str(p), "--from", "garbage", "--rows-json", str(p)]) == 2


def test_shipped_seed_pack_is_k_anonymous():
    """Project rule: every aggregate that ships is k>=5. Guards the Bronx seed pack bundled in the app."""
    import sqlite3
    from pathlib import Path

    seed = Path(__file__).resolve().parents[2] / "mobile" / "assets" / "db" / "bronx_curbs_seed.db"
    con = sqlite3.connect(f"file:{seed}?mode=ro", uri=True)
    try:
        assert con.execute("SELECT COUNT(*) FROM ticket_risk WHERE n < 5").fetchone()[0] == 0
        assert con.execute("SELECT COUNT(*) FROM street_risk WHERE total < 5").fetchone()[0] == 0
    finally:
        con.close()
