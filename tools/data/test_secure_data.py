"""Unit tests for secure_data.py (offline; no network). Run: python3 -m pytest tools/data/test_secure_data.py"""
import importlib.util, io, json, os, sys, urllib.error
from pathlib import Path

_spec = importlib.util.spec_from_file_location("secure_data", Path(__file__).with_name("secure_data.py"))
sd = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(sd)


class _Resp:
    def __init__(self, body): self.body = body
    def read(self): return self.body
    def __enter__(self): return self
    def __exit__(self, *a): return False


def test_get_retries_with_exponential_backoff(monkeypatch):
    calls, sleeps = [], []
    def fake(req, timeout=None):
        calls.append(timeout)
        if len(calls) < 4: raise urllib.error.HTTPError("u", 503, "x", {}, None)
        return _Resp(b"[1]")
    monkeypatch.setattr(sd.urllib.request, "urlopen", fake)
    assert sd.get("http://x", sleep=sleeps.append) == b"[1]"
    assert len(calls) == 4 and all(t == sd.TIMEOUT for t in calls)
    assert sleeps[0] < sleeps[1] < sleeps[2]            # grows exponentially (jitter < 0.5)


def test_get_does_not_retry_client_errors(monkeypatch):
    n = []
    def fake(req, timeout=None): n.append(1); raise urllib.error.HTTPError("u", 400, "bad", {}, None)
    monkeypatch.setattr(sd.urllib.request, "urlopen", fake)
    try: sd.get("http://x", sleep=lambda s: None); assert False
    except urllib.error.HTTPError: pass
    assert len(n) == 1


def test_get_gives_up_after_tries(monkeypatch):
    monkeypatch.setattr(sd.urllib.request, "urlopen", lambda r, timeout=None: (_ for _ in ()).throw(TimeoutError("t")))
    try: sd.get("http://x", tries=3, sleep=lambda s: None); assert False
    except TimeoutError: pass


def test_atomic_write_leaves_no_partial_file(tmp_path):
    p = tmp_path / "a.json"; p.write_text("old")
    def boom(f): f.write("partial"); raise RuntimeError("x")
    try: sd.atomic_write(str(p), boom); assert False
    except RuntimeError: pass
    assert p.read_text() == "old" and [x.name for x in tmp_path.iterdir()] == ["a.json"]
    sd.write_json(str(p), [1, 2]); assert json.loads(p.read_text()) == [1, 2]


def _ds(**kw):
    d = sd.D("t", "abcd-1234", "x=1", "role", page=2, **kw); return d


def _fake_pages(rows, log):
    def fetch(url):
        log.append(url)
        qs = dict(p.split("=", 1) for p in url.split("?", 1)[1].split("&"))
        off, lim = int(qs["%24offset"]), int(qs["%24limit"])
        return [dict(r) for r in rows[off:off + lim]]
    return fetch


def test_paging_orders_by_id_and_dedupes(tmp_path):
    rows = [{":id": f"r{i}", "v": i} for i in range(5)]; rows.insert(3, dict(rows[2]))   # duplicate across a page edge
    log = []
    out, st = sd.assemble(_ds(), "x=1", str(tmp_path / "parts"), _fake_pages(rows, log))
    assert [r[":id"] for r in out] == ["r0", "r1", "r2", "r3", "r4"] and st["duplicates_dropped"] == 1
    assert all("%24order=%3Aid" in u for u in log)


def test_resume_reuses_completed_pages(tmp_path):
    rows = [{":id": f"r{i}"} for i in range(5)]; parts = str(tmp_path / "parts"); log = []
    gen = sd.fetch_pages(_ds(), "x=1", parts, _fake_pages(rows, log)); next(gen); next(gen)   # "crash" after 2 pages
    log2 = []
    out, st = sd.assemble(_ds(), "x=1", parts, _fake_pages(rows, log2))
    assert len(out) == 5 and len(log2) == 1 and st["pages_resumed"] == 2       # only the last page re-fetched


def test_resume_discards_pages_when_filter_changes(tmp_path):
    rows = [{":id": f"r{i}"} for i in range(4)]; parts = str(tmp_path / "parts")
    sd.assemble(_ds(), "x=1", parts, _fake_pages(rows, []))
    log = []; sd.assemble(_ds(), "x=2", parts, _fake_pages(rows, log))
    assert len(log) >= 2


def test_event_feeds_have_since_filter_and_date_col():
    ev = [d for d in sd.DATASETS if d["kind"] == "event"]
    assert ev and all(d["date_cols"] and sd.SINCE_TS in d["where"] for d in ev)
    assert sd.SINCE == "2025-01-01"


def test_superseded_not_in_datasets_and_ids_unique():
    keys = [d["key"] for d in sd.DATASETS]; ids = [d["id"] for d in sd.DATASETS]
    assert not (set(sd.SUPERSEDED) & set(keys)) and len(keys) == len(set(keys)) and len(ids) == len(set(ids))
    assert "hn5i-inap" in ids and "uvpi-gqnh" not in ids and "nc67-uf89" not in ids and "qmh3-uvgq" not in ids


def test_parking_is_aggregate_only_and_privacy_safe():
    ds = next(d for d in sd.DATASETS if d["id"] == "9mwx-gamw")
    p = sd.row_params(ds, sd.resolve_where(ds, "2026-12-01"), 10, 0)
    text = " ".join(map(str, p.values())).lower()
    assert ds["kind"] == "agg" and "count(*)" in text and not any(c in text for c in sd.FORBIDDEN_COLS)
    assert "2026-12-01T23:59:59" in p["$where"] and "2025-01-01" in p["$where"]
    rows = sd.clean_rows(ds, [{"street_name": "A", "n": "9"}, {"street_name": "B", "n": "4"}])
    assert rows == [{"street_name": "A", "n": 9}]                                 # cell < 5 suppressed
    try: sd.clean_rows(ds, [{"plate_id": "X", "n": "9"}]); assert False
    except RuntimeError: pass


def test_pii_columns_dropped_from_flagged_sets():
    ds = sd.D("p", "abcd-1234", "x", "r", pii=True)
    r = sd.clean_rows(ds, [{":id": "1", "borough": "Bronx", "applicant_last_name": "Z", "owner_s_business_name": "Q", ":version": "v"}])
    assert r == [{":id": "1", "borough": "Bronx"}]


def test_311_has_no_personal_or_address_fields():
    ds = next(d for d in sd.DATASETS if d["id"] == "erm2-nwe9")
    assert "incident_address" not in ds["select"] and "resolution_description" not in ds["select"]


def test_age_label():
    now = sd.dt.datetime(2026, 12, 1, tzinfo=sd.dt.timezone.utc)
    a = sd.age_fields("2024-04-24T00:00:00Z", now)
    assert a["age_days"] == 951 and "2024-04-24" in a["age_label"]
    assert sd.age_fields(None)["age_days"] is None


def test_check_exit_codes():
    ds = [sd.D("a", "aaaa-aaaa", "x=1", "r", kind="base")]
    man = {"a": {"fingerprint": sd.fingerprint(ds[0]), "where": "x=1", "source_updated_utc": "2026-01-01T00:00:00Z"}}
    lines = []
    assert sd.check(man, ds, up_fn=lambda i: "2026-01-01T00:00:00Z", log=lines.append) == 0
    assert sd.check(man, ds, up_fn=lambda i: "2026-02-01T00:00:00Z", log=lines.append) == 2
    assert sd.check(man, ds, up_fn=lambda i: None, log=lines.append) == 1
    assert sd.check({}, ds, up_fn=lambda i: None, log=lines.append) == 2              # NEW
    assert sd.check({"a": dict(man["a"], fingerprint="zzz")}, ds, up_fn=lambda i: "2026-01-01T00:00:00Z", log=lines.append) == 2   # definition drift
    assert sd.check({**man, "trees2015": {}}, ds, up_fn=lambda i: "2026-01-01T00:00:00Z", log=lines.append) == 2   # superseded left behind


def test_prune_removes_superseded(tmp_path):
    (tmp_path / "trees2015.json").write_text("[]"); man = {"trees2015": {}, "x": {}}
    sd.prune(man, str(tmp_path), log=lambda s: None)
    assert "trees2015" not in man and not (tmp_path / "trees2015.json").exists() and "x" in man


def test_stable_count_waits_for_two_agreeing_reads(monkeypatch):
    seq = iter([6337, 6341, 6341]); monkeypatch.setattr(sd, "count_once", lambda i, w: next(seq)); monkeypatch.setattr(sd.time, "sleep", lambda s: None)
    assert sd.stable_count("a", "w") == (6341, [6337, 6341, 6341])


def test_empty_geometry_counter():
    rows = [{"the_geom": {"type": "MultiLineString", "coordinates": []}}, {"the_geom": {"coordinates": [[1, 2]]}}, {"x": 1}]
    assert sd.empty_geom_rows(rows) == 1


def test_month_windows_cover_since_to_today():
    w = sd.month_windows("2026-02-10")
    assert w[0] == ("2025-01-01T00:00:00", "2025-02-01T00:00:00") and w[-1] == ("2026-02-01T00:00:00", "2026-03-01T00:00:00") and len(w) == 14
    assert all(a[1] == b[0] for a, b in zip(w, w[1:]))


def test_agg_fetched_per_month_window(tmp_path):
    ds = next(d for d in sd.DATASETS if d["kind"] == "agg"); urls = []
    def fetch(u): urls.append(u); return [{"street_name": "A", "n": "7"}]
    out, st = sd.assemble(ds, sd.resolve_where(ds), str(tmp_path / "p"), fetch)
    assert len(urls) == len(sd.month_windows()) == len(out) and all("%24offset=0" in u for u in urls)


# ---------------------------------------------------------------- review additions
def _ds_by(id_): return next(d for d in sd.DATASETS if d["id"] == id_)


def test_banned_datasets_unreachable_from_every_code_path():
    for bad in ("nc67-uf89", "qmh3-uvgq"):
        for fn in (lambda: sd.D("x", bad, "1=1", "r"), lambda: sd.q(bad, {}), lambda: sd.source_updated(bad)):
            try: fn(); assert False, bad
            except RuntimeError: pass
    assert not (sd.BANNED_IDS & {d["id"] for d in sd.DATASETS})


def test_ramps_status_e7gc_uses_borough_text_not_a_bbox_or_wrong_geom_column():
    # live: e7gc-ub6z geometry column is `the_geom` (Point); borough is upper-case text; bbox would leak 1,183 Manhattan + 1,965 Queens ramps
    w = _ds_by("e7gc-ub6z")["where"]
    assert w == "borough='BRONX'" and "within_box" not in w and "location" not in w


def test_parking_county_filter_is_multi_spelling_in_list():
    w = _ds_by("9mwx-gamw")["where"]
    assert "violation_county in ('BX','Bronx')" in w and "violation_county=" not in w.replace(" ", "")


def test_street_closures_use_X_borough_code_bronx_is_not_B_or_BX():
    # live: i6b5-j7bu borough_code values Q,B,X,S,M ; X = Bronx (276 rows >=2025), B = Brooklyn
    for id_ in ("i6b5-j7bu", "ffaf-8mrv"):
        w = _ds_by(id_)["where"]; assert "borough_code='X'" in w and "'B'" not in w and "'BX'" not in w


def test_checkpoint_never_persists_pii_or_forbidden_fields(tmp_path):
    ds = sd.D("p", "abcd-1234", "x=1", "r", pii=True, page=5)
    raw = [{":id": "1", "borough": "Bronx", "applicant_last_name": "ZZPII", "owner_name": "QQPII"}]
    sd.assemble(ds, "x=1", str(tmp_path / "parts"), lambda u: [dict(r) for r in raw])
    # parts dir is left in place by assemble(); inspect every checkpoint on disk
    blob = "".join(p.read_text() for p in (tmp_path / "parts").iterdir())
    assert "ZZPII" not in blob and "QQPII" not in blob
    bad = sd.D("f", "abcd-1235", "x=1", "r", page=5)
    try: sd.assemble(bad, "x=1", str(tmp_path / "p2"), lambda u: [{":id": "1", "plate_id": "SECRET"}]); assert False
    except RuntimeError: pass
    assert "SECRET" not in "".join(p.read_text() for p in (tmp_path / "p2").iterdir())


ICS = ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nDESCRIPTION:ASP suspended for Test Day. Parking \r\n\tmeters off\\, rules apply\r\n"
       "DTEND;VALUE=DATE:20250102\r\nDTSTART;VALUE=DATE:20250101\r\nSUMMARY;LANGUAGE=en-us:Alternate Side Parking Suspended\r\nEND:VEVENT\r\n"
       "BEGIN:VEVENT\r\nDTSTART;VALUE=DATE:20241231\r\nSUMMARY:old\r\nEND:VEVENT\r\nBEGIN:VEVENT\r\nDTSTART;VALUE=DATE:2025XXXX\r\nSUMMARY:bad\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n")


def test_asp_ics_parse_unfold_unescape_and_bad_dates():
    ev = sd.parse_asp_ics(ICS)
    assert [e["start"] for e in ev] == ["2024-12-31", "2025-01-01"]            # malformed date dropped
    e = ev[1]; assert e["suspended"] and e["end_exclusive"] == "2025-01-02" and "Parking meters off, rules apply" in e["description"].replace("  ", " ")


def test_asp_fetch_filters_since_hashes_and_tolerates_only_future_404(tmp_path):
    def fetch(u):
        if "2027" in u: raise urllib.error.HTTPError(u, 404, "nf", {}, None)
        return ICS.encode()
    e = sd.fetch_asp(str(tmp_path), today="2026-12-02", fetch=fetch)
    assert e["rows"] == 2 * 1 and e["sources"][-1]["status"] == "not published" and e["sha256"] == sd.sha(str(tmp_path / "asp_calendar.json"))
    assert all(r["start"] >= sd.SINCE for r in json.loads((tmp_path / "asp_calendar.json").read_text()))
    def fetch_missing_current(u):
        if "2026" in u: raise urllib.error.HTTPError(u, 404, "nf", {}, None)
        return ICS.encode()
    try: sd.fetch_asp(str(tmp_path), today="2026-12-02", fetch=fetch_missing_current); assert False
    except urllib.error.HTTPError: pass
    m = {sd.ASP_KEY: e}; ok = lambda u: ICS.encode() if "2027" not in u else (_ for _ in ()).throw(urllib.error.HTTPError(u, 404, "nf", {}, None))
    assert sd.check_asp(m, ok, "2026-12-02", log=lambda s: None) == "current"
    assert sd.check_asp(m, lambda u: ICS.encode() + b"x" if "2026" in u else ok(u), "2026-12-02", log=lambda s: None) == "changed"
    assert sd.check_asp(m, lambda u: (_ for _ in ()).throw(OSError("net")), "2026-12-02", log=lambda s: None) == "unknown"


def test_asp_host_allowlist_and_year_bounds():
    try: sd.fetch_ics_bytes("https://evil.example/2026-alternate-side.ics"); assert False
    except RuntimeError: pass
    assert sd.asp_url(2026) == "https://www.nyc.gov/html/dot/downloads/misc/2026-alternate-side.ics"
    assert sd.asp_years("2026-12-02") == [2025, 2026, 2027]


def test_check_includes_asp_and_reports_keys():
    ds = [sd.D("a", "aaaa-aaaa", "x=1", "r", kind="base")]
    man = {"a": {"fingerprint": sd.fingerprint(ds[0]), "where": "x=1", "source_updated_utc": "2026-01-01T00:00:00Z"}}
    ch = []; lines = []
    rc = sd.check(man, ds, up_fn=lambda i: "2026-02-01T00:00:00Z", log=lines.append, with_asp=True, asp_fetch=lambda u: ICS.encode(), keys_out=ch)
    assert rc == 2 and set(ch) == {"a", sd.ASP_KEY}


def test_out_dir_lock_blocks_second_run(tmp_path):
    h = sd.lock_out_dir(str(tmp_path))
    try: sd.lock_out_dir(str(tmp_path)); assert False
    except SystemExit: pass
    h.close()
    sd.lock_out_dir(str(tmp_path)).close()


def test_repo_manifest_is_consistent_with_policy():
    man = json.loads(Path(__file__).with_name("MANIFEST.json").read_text())
    assert not (sd.BANNED_IDS & {m["id"] for m in man.values()}) and not (set(man) & set(sd.SUPERSEDED))
    assert sd.ASP_KEY in man and man[sd.ASP_KEY]["since"] == sd.SINCE
    assert all(len(m["sha256"]) == 64 for m in man.values())
    for d in sd.DATASETS:                                  # committed manifest matches current definitions (no silent drift)
        if d["key"] in man and man[d["key"]].get("fingerprint"): assert man[d["key"]]["fingerprint"] == sd.fingerprint(d), d["key"]
