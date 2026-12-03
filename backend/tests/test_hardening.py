import sqlite3
import sys
from pathlib import Path

import pytest
from fastapi import FastAPI, Request
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from api import hardening  # noqa: E402
from api.hardening import RateLimiter, Settings, classify  # noqa: E402


class FakeClock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def make_app(tmp_path, clock=None, **kw):
    app = FastAPI()

    @app.get("/v1/ping")
    def ping():
        return {"ok": True}

    @app.get("/healthz")
    def healthz():
        return {"status": "ok"}

    @app.post("/v1/pulse/departures")
    async def pulse(request: Request):
        return {"len": len(await request.body())}

    @app.post("/v1/reports")
    async def reports(request: Request):
        return {"len": len(await request.body())}

    s = Settings(**kw)
    hardening.install(app, packs_dir=lambda: tmp_path, db_path=lambda: tmp_path / "p.db", settings=s, clock=clock)
    return app


def test_classify():
    assert classify("GET", "/v1/anything") == "get"
    assert classify("POST", "/v1/pulse/departures") == "pulse"
    assert classify("POST", "/v1/reports/") == "reports"
    assert classify("POST", "/v1/other") == "post"
    assert classify("GET", "/readyz") == "ready" and classify("HEAD", "/readyz/") == "ready"


def test_token_bucket_burst_refill_and_isolation():
    clk = FakeClock()
    rl = RateLimiter({"pulse": (6, 3)}, clk)          # 6/min = 1 token per 10 s, burst 3
    assert [rl.check("1.1.1.1", "pulse")[0] for _ in range(3)] == [True, True, True]
    ok, retry = rl.check("1.1.1.1", "pulse")
    assert not ok and 9.0 < retry <= 10.0
    assert rl.check("2.2.2.2", "pulse")[0]            # other clients are unaffected
    clk.t += 10
    assert rl.check("1.1.1.1", "pulse")[0]
    assert not rl.check("1.1.1.1", "pulse")[0]
    clk.t += 1000                                      # refill is capped at burst
    assert [rl.check("1.1.1.1", "pulse")[0] for _ in range(4)] == [True, True, True, False]


def test_unlimited_when_zero():
    rl = RateLimiter({"get": (0, 0)}, FakeClock())
    assert all(rl.check("x", "get")[0] for _ in range(1000))


def test_prune_bounds_memory(monkeypatch):
    monkeypatch.setattr(hardening, "MAX_TRACKED_CLIENTS", 10)
    clk = FakeClock()
    rl = RateLimiter({"get": (60, 5)}, clk)
    for i in range(10):
        rl.check(f"10.0.0.{i}", "get")
    clk.t += 60                                        # everyone fully refilled -> prunable
    rl.check("10.0.1.1", "get")
    assert len(rl._state) <= 2
    for i in range(30):                                # all active: oldest half shed, never unbounded
        rl.check(f"10.0.2.{i}", "get")
    assert len(rl._state) <= 10


def test_http_rate_limit_429_with_retry_after_and_fake_clock(tmp_path):
    clk = FakeClock()
    app = make_app(tmp_path, clock=clk, limits={"get": (60, 5), "pulse": (6, 2), "reports": (6, 2), "post": (6, 2)})
    with TestClient(app) as c:
        body = {"segment_id": "abc123def456"}
        assert [c.post("/v1/pulse/departures", json=body).status_code for _ in range(2)] == [200, 200]
        r = c.post("/v1/pulse/departures", json=body)
        assert r.status_code == 429 and int(r.headers["retry-after"]) >= 1
        assert r.headers["x-content-type-options"] == "nosniff"      # headers also on rejections
        # the POST bucket is separate from reports and GET
        assert c.post("/v1/reports", json=body).status_code == 200
        assert c.get("/v1/ping").status_code == 200
        clk.t += 10
        assert c.post("/v1/pulse/departures", json=body).status_code == 200
        # GET burst of 5 then 429, health is never limited
        for _ in range(5):                      # the clock jump refilled the GET bucket to its burst of 5
            assert c.get("/v1/ping").status_code == 200
        assert c.get("/v1/ping").status_code == 429
        assert all(c.get("/healthz").status_code == 200 for _ in range(20))
    m = app.state.hardening["metrics"]
    assert m.rate_limited["pulse"] == 1 and m.rate_limited["get"] >= 1


def test_app_level_clock_monkeypatch(tmp_path, monkeypatch):
    clk = FakeClock()
    monkeypatch.setattr(hardening, "_clock", clk)
    app = make_app(tmp_path, limits={"get": (60, 1), "pulse": (0, 0), "reports": (0, 0), "post": (0, 0)})
    with TestClient(app) as c:
        assert c.get("/v1/ping").status_code == 200
        assert c.get("/v1/ping").status_code == 429
        clk.t += 1
        assert c.get("/v1/ping").status_code == 200


def test_rate_limit_disabled(tmp_path):
    app = make_app(tmp_path, rate_limit_enabled=False, limits={"get": (1, 1), "pulse": (1, 1), "reports": (1, 1), "post": (1, 1)})
    with TestClient(app) as c:
        assert all(c.get("/v1/ping").status_code == 200 for _ in range(10))


def test_xff_ignored_unless_trusted(tmp_path):
    lim = {"get": (60, 1), "pulse": (0, 0), "reports": (0, 0), "post": (0, 0)}
    app = make_app(tmp_path, clock=FakeClock(), limits=lim)       # TRUST_PROXY off: spoofing XFF must not help
    with TestClient(app) as c:
        assert c.get("/v1/ping", headers={"x-forwarded-for": "9.9.9.1"}).status_code == 200
        assert c.get("/v1/ping", headers={"x-forwarded-for": "9.9.9.2"}).status_code == 429
    app = make_app(tmp_path, clock=FakeClock(), limits=lim, trust_proxy=True, proxy_hops=1)
    with TestClient(app) as c:
        assert c.get("/v1/ping", headers={"x-forwarded-for": "1.1.1.1"}).status_code == 200
        assert c.get("/v1/ping", headers={"x-forwarded-for": "2.2.2.2"}).status_code == 200
        assert c.get("/v1/ping", headers={"x-forwarded-for": "2.2.2.2"}).status_code == 429
        # a client-supplied left-most entry cannot dodge the limit: only the proxy-appended right-most counts
        assert c.get("/v1/ping", headers={"x-forwarded-for": "6.6.6.6, 2.2.2.2"}).status_code == 429


def test_client_ip_helper():
    s = Settings(trust_proxy=True, proxy_hops=2)
    scope = {"client": ("10.0.0.1", 1), "headers": [(b"x-forwarded-for", b"evil, 3.3.3.3, 10.1.1.1")]}
    assert hardening.client_ip(scope, s) == "3.3.3.3"
    assert hardening.client_ip({"client": ("10.0.0.1", 1), "headers": [(b"x-forwarded-for", b"garbage, nope")]}, s) == "10.0.0.1"
    assert hardening.client_ip({"client": ("10.0.0.1", 1), "headers": []}, s) == "10.0.0.1"
    assert hardening.client_ip(scope, Settings()) == "10.0.0.1"


def test_body_size_cap_declared_and_chunked(tmp_path):
    app = make_app(tmp_path, rate_limit_enabled=False, max_body_bytes=100)
    with TestClient(app) as c:
        assert c.post("/v1/reports", content=b"x" * 100).status_code == 200
        r = c.post("/v1/reports", content=b"x" * 101)
        assert r.status_code == 413
        # chunked (no Content-Length)
        def gen():
            yield b"x" * 60
            yield b"x" * 60
        assert c.post("/v1/reports", content=gen()).status_code == 413
        def small():
            yield b"x" * 30
            yield b"x" * 30
        r = c.post("/v1/reports", content=small())
        assert r.status_code == 200 and r.json()["len"] == 60          # replayed intact to the route
        assert c.get("/v1/ping").status_code == 200                    # GETs are not body-checked
    assert app.state.hardening["metrics"].body_too_large == 2


def test_cors_default_localhost_only(tmp_path):
    app = make_app(tmp_path, rate_limit_enabled=False)
    with TestClient(app) as c:
        ok = c.get("/v1/ping", headers={"Origin": "http://localhost:5173"})
        assert ok.headers.get("access-control-allow-origin") == "http://localhost:5173"
        for origin in ("https://evil.example", "http://localhost.evil.example", "http://127.0.0.1.evil.example"):
            assert "access-control-allow-origin" not in c.get("/v1/ping", headers={"Origin": origin}).headers
        pre = c.options("/v1/reports", headers={"Origin": "https://evil.example", "Access-Control-Request-Method": "POST"})
        assert "access-control-allow-origin" not in pre.headers


def test_cors_env_allowlist(tmp_path, monkeypatch):
    monkeypatch.setenv("CURBWATCH_CORS_ORIGINS", "https://app.example.com, https://b.example.com/")
    s = Settings.from_env()
    assert s.cors_origins == ("https://app.example.com", "https://b.example.com")
    app = make_app(tmp_path, rate_limit_enabled=False, cors_origins=s.cors_origins)
    with TestClient(app) as c:
        assert c.get("/v1/ping", headers={"Origin": "https://app.example.com"}).headers["access-control-allow-origin"] == "https://app.example.com"
        # when an allowlist is configured, localhost is no longer implicitly allowed
        assert "access-control-allow-origin" not in c.get("/v1/ping", headers={"Origin": "http://localhost:3000"}).headers
        pre = c.options("/v1/reports", headers={"Origin": "https://app.example.com", "Access-Control-Request-Method": "POST",
                                                "Access-Control-Request-Headers": "content-type"})
        assert pre.status_code == 200


def test_security_headers_and_hsts(tmp_path):
    app = make_app(tmp_path, rate_limit_enabled=False, trust_proxy=True)
    with TestClient(app) as c:
        r = c.get("/v1/ping")
        assert r.headers["x-frame-options"] == "DENY" and r.headers["referrer-policy"] == "no-referrer"
        assert "default-src 'none'" in r.headers["content-security-policy"]
        assert "strict-transport-security" not in r.headers
        r = c.get("/v1/ping", headers={"x-forwarded-proto": "https"})
        assert "max-age" in r.headers["strict-transport-security"]
    app = make_app(tmp_path, rate_limit_enabled=False)             # proxy not trusted: header ignored
    with TestClient(app) as c:
        assert "strict-transport-security" not in c.get("/v1/ping", headers={"x-forwarded-proto": "https"}).headers


def _db(tmp_path):
    con = sqlite3.connect(tmp_path / "p.db")
    con.execute("CREATE TABLE t(x)")
    con.commit()
    con.close()


def test_readyz(tmp_path):
    _db(tmp_path)
    app = make_app(tmp_path, rate_limit_enabled=False, readyz_cache_seconds=0)
    with TestClient(app) as c:
        r = c.get("/readyz")
        assert r.status_code == 503 and r.json()["checks"]["packs_present"]["detail"] == "missing: B"
        assert r.json()["checks"]["db_writable"]["ok"] is True
        (tmp_path / "bronx_curbs_seed.db").write_bytes(b"x")
        r = c.get("/readyz")
        assert r.status_code == 200 and r.json()["status"] == "ready"
        assert str(tmp_path) not in r.text                           # no filesystem paths leaked


def test_readyz_takes_no_write_lock(tmp_path):
    """Regression: the old probe ran BEGIN IMMEDIATE, so it contended with (and was blocked by) real writers."""
    _db(tmp_path)
    (tmp_path / "bronx_curbs_seed.db").write_bytes(b"x")
    app = make_app(tmp_path, rate_limit_enabled=False, readyz_cache_seconds=0)
    with TestClient(app) as c:
        writer = sqlite3.connect(tmp_path / "p.db", timeout=0.1)
        writer.execute("BEGIN IMMEDIATE")                            # a writer holds the lock for the whole check
        try:
            r = c.get("/readyz")
            assert r.status_code == 200 and r.json()["checks"]["db_writable"]["ok"] is True
        finally:
            writer.rollback()
            writer.close()
        # and the probe leaves no lock behind: a writer can still get the lock right after
        w2 = sqlite3.connect(tmp_path / "p.db", timeout=0.1)
        w2.execute("BEGIN IMMEDIATE")
        w2.rollback()
        w2.close()


def test_readyz_not_ready_when_db_missing_or_unreadable(tmp_path):
    ok, detail = hardening.check_db_writable(tmp_path / "nope.db")
    assert (ok, detail) == (False, "missing")
    bad = tmp_path / "bad.db"
    bad.write_bytes(b"this is not sqlite" * 50)
    ok, detail = hardening.check_db_writable(bad)
    assert not ok and detail == "DatabaseError"


def test_readyz_cached_and_rate_limited(tmp_path, monkeypatch):
    _db(tmp_path)
    (tmp_path / "bronx_curbs_seed.db").write_bytes(b"x")
    calls = []
    real = hardening.check_db_writable
    monkeypatch.setattr(hardening, "check_db_writable", lambda p: (calls.append(1), real(p))[1])
    clk = FakeClock()
    app = make_app(tmp_path, clock=clk, readyz_cache_seconds=5,
                   limits={"get": (0, 0), "ready": (60, 3)})
    with TestClient(app) as c:
        assert [c.get("/readyz").status_code for _ in range(3)] == [200, 200, 200]
        assert len(calls) == 1                                        # 3 calls inside the TTL -> one real check
        r = c.get("/readyz")                                          # burst of 3 is spent: now throttled
        assert r.status_code == 429 and "retry-after" in r.headers
        clk.t += 6                                                    # TTL over (and a token has refilled)
        assert c.get("/readyz").status_code == 200 and len(calls) == 2
        assert c.get("/healthz").status_code == 200                   # liveness stays exempt


def test_readyz_db_unwritable(tmp_path):
    blocker = tmp_path / "file"
    blocker.write_text("x")
    ok, detail = hardening.check_db_writable(blocker / "sub" / "p.db")   # parent is a file -> not usable
    assert not ok and detail


def test_metrics_content_and_token(tmp_path):
    app = make_app(tmp_path, rate_limit_enabled=False, metrics_token="s3cret")
    with TestClient(app) as c:
        c.get("/v1/ping")
        c.get("/nope/with-id-12345")
        assert c.get("/metrics").status_code == 401
        assert c.get("/metrics", headers={"Authorization": "Bearer wrong"}).status_code == 401
        r = c.get("/metrics", headers={"Authorization": "Bearer s3cret"})
        assert r.status_code == 200
        t = r.text
        assert 'curbwatch_http_requests_total{method="GET",route="/v1/ping",status="200"} 1' in t
        assert 'route="unmatched"' in t and "12345" not in t         # raw paths never become labels
        assert "curbwatch_rate_limited_total" in t and "curbwatch_uptime_seconds" in t
    app = make_app(tmp_path, rate_limit_enabled=False)               # no token configured -> open (aggregate data only)
    with TestClient(app) as c:
        assert c.get("/metrics").status_code == 200


def test_main_app_has_hardening_installed(tmp_path, monkeypatch):
    import api.main as m
    monkeypatch.setattr(m, "PACKS_DIR", tmp_path)
    monkeypatch.setattr(m, "PULSE_DB", tmp_path / "pulse.db")
    with TestClient(m.app) as c:
        assert c.get("/healthz").headers["x-content-type-options"] == "nosniff"
        assert c.get("/readyz").status_code == 503                  # no pack in tmp_path
        assert c.post("/v1/reports", content=b"x" * 20000).status_code == 413
        assert "access-control-allow-origin" not in c.get("/healthz", headers={"Origin": "https://evil.example"}).headers


def test_warns_once_when_proxy_header_seen_but_untrusted(tmp_path, capsys):
    app = make_app(tmp_path, rate_limit_enabled=False)
    with TestClient(app) as c:
        c.get("/v1/ping", headers={"x-forwarded-for": "1.2.3.4"})
        c.get("/v1/ping", headers={"x-forwarded-for": "1.2.3.5"})
    out = capsys.readouterr().out
    assert out.count("X-Forwarded-For seen") == 1 and "1.2.3" not in out


def test_flagged_feed_bounds_and_expiry(tmp_path, monkeypatch):
    import time
    import api.main as m
    monkeypatch.setattr(m, "PACKS_DIR", tmp_path)
    monkeypatch.setattr(m, "PULSE_DB", tmp_path / "flagged.db")
    with TestClient(m.app) as c:
        H = {"Authorization": "Bearer test-admin-token"}
        assert c.get("/v1/reports/flagged", params={"limit": 0}, headers=H).status_code == 422
        assert c.get("/v1/reports/flagged", params={"limit": 101}, headers=H).status_code == 422
        assert c.get("/v1/reports/flagged", params={"offset": 1001}, headers=H).status_code == 422
        old = int(time.time()) - m.REPORT_TTL_S - 60
        con = sqlite3.connect(tmp_path / "flagged.db")
        for i in range(6):
            con.execute("INSERT INTO reports VALUES(?,?,?,?)", ("segOLD001", "rule_wrong", f"h{i}", old))
        con.commit()
        con.close()
        assert c.get("/v1/reports/flagged", headers=H).json()["segments"] == []      # expired rows are ignored


# ---------------------------------------------------------------------------------------------------------------
# Team X-E audit additions (2026-12-01)
# ---------------------------------------------------------------------------------------------------------------

def _scope(peer="203.0.113.9", xff=(), method="GET", path="/v1/ping"):
    return {"type": "http", "method": method, "path": path, "client": (peer, 1234),
            "headers": [(b"x-forwarded-for", v.encode()) for v in xff]}


def test_ipv6_clients_share_a_bucket_per_64_and_v4_mapped_is_v4():
    s = Settings(trust_proxy=False)
    a = hardening.client_ip(_scope("2001:db8:1:2::1"), s)
    b = hardening.client_ip(_scope("2001:db8:1:2:ffff:ffff:ffff:ffff"), s)
    c = hardening.client_ip(_scope("2001:db8:1:3::1"), s)
    assert a == b and a != c and a.endswith("/64")
    assert hardening.client_ip(_scope("::ffff:198.51.100.7"), s) == "198.51.100.7"
    # an attacker walking one /64 can no longer mint fresh buckets
    rl = RateLimiter({"get": (60, 5)}, FakeClock())
    allowed = sum(rl.check(hardening.client_ip(_scope(f"2001:db8:9:9::{i:x}"), s), "get")[0] for i in range(200))
    assert allowed == 5
    assert len(rl._state) == 1


def test_xff_uses_all_header_lines_so_client_cannot_spoof_via_first_line():
    s = Settings(trust_proxy=True, proxy_hops=1)
    # client sent "X-Forwarded-For: 6.6.6.6" as its own line; the proxy appended a second line with the real peer.
    assert hardening.client_ip(_scope("10.0.0.1", xff=["6.6.6.6", "198.51.100.20"]), s) == "198.51.100.20"
    # one comma-joined line behaves the same
    assert hardening.client_ip(_scope("10.0.0.1", xff=["6.6.6.6, 198.51.100.20"]), s) == "198.51.100.20"
    # two hops: the client is second from the right
    s2 = Settings(trust_proxy=True, proxy_hops=2)
    assert hardening.client_ip(_scope("10.0.0.1", xff=["6.6.6.6", "198.51.100.20, 10.1.1.1"]), s2) == "198.51.100.20"
    # garbage / too short falls back to the peer
    assert hardening.client_ip(_scope("10.0.0.1", xff=["not-an-ip"]), s) == "10.0.0.1"
    assert hardening.client_ip(_scope("10.0.0.1", xff=["198.51.100.20"]), s2) == "10.0.0.1"
    # header ignored entirely when proxy is not trusted
    assert hardening.client_ip(_scope("10.0.0.1", xff=["198.51.100.20"]), Settings()) == "10.0.0.1"


def test_download_has_its_own_small_bucket():
    assert classify("GET", "/v1/packs/download/B") == "download"
    assert classify("GET", "/v1/packs/manifest") == "get"
    assert Settings().limits["download"][0] <= 10
    clk = FakeClock()
    app = make_app(tmp_path=Path("/tmp"), clock=clk, limits={"get": (120, 120), "download": (6, 2)})

    @app.get("/v1/packs/download/{b}")
    def dl(b: str):
        return {"b": b}
    with TestClient(app) as c:
        codes = [c.get("/v1/packs/download/B").status_code for _ in range(4)]
        assert codes == [200, 200, 429, 429]
        assert c.get("/v1/ping").status_code == 200          # other GETs unaffected


def test_unknown_http_methods_do_not_grow_metrics(tmp_path):
    app = make_app(tmp_path, rate_limit_enabled=False)
    with TestClient(app) as c:
        for i in range(25):
            c.request(f"FOO{i}", "/v1/ping")
        c.get("/v1/ping")
        m = app.state.hardening["metrics"]
        assert {k[0] for k in m.requests} <= set(hardening.KNOWN_METHODS) | {"OTHER"}
        assert len(m.requests) <= 4


def test_daily_counter_limit_rollover_and_bounded():
    t = [86400 * 100.0]
    d = hardening.DailyCounter(3, clock=lambda: t[0], max_clients=4)
    assert [d.hit("a") for _ in range(5)] == [True, True, True, False, False]
    assert d.hit("b")                                   # other clients unaffected
    t[0] += 86400                                       # next UTC day
    assert d.hit("a")
    for i in range(50):                                  # flood of distinct clients never exceeds the cap
        d.hit(f"c{i}")
        assert len(d._d) <= 4
    assert hardening.DailyCounter(0).hit("x") and hardening.DailyCounter(0).hit("x")   # 0 = off


def _main_client(tmp_path, monkeypatch, name="x.db"):
    import api.main as m
    monkeypatch.setattr(m, "PACKS_DIR", tmp_path)
    monkeypatch.setattr(m, "PULSE_DB", tmp_path / name)
    return m, TestClient(m.app)


def test_report_per_ip_daily_cap_defeats_reporter_id_rotation(tmp_path, monkeypatch):
    m, client = _main_client(tmp_path, monkeypatch, "ipcap.db")
    with client as c:
        m.GUARD.reports_per_ip_daily = 4
        codes = [c.post("/v1/reports", json={"segment_id": "segAAA001", "kind": "rule_wrong",
                                             "reporter": f"fakeinstall{i:04d}"}).status_code for i in range(7)]
        assert codes == [202, 202, 202, 202, 429, 429, 429]
        r = c.post("/v1/reports", json={"segment_id": "segAAA001", "kind": "rule_wrong", "reporter": "fakeinstall9999"})
        assert "daily" in r.json()["detail"]             # app maps 'daily' in the detail to its "daily limit" message
        # the cap is durable (SQLite), not per process: it holds after a "restart" (fresh guard object, same secret + database)
        from api import report_guard
        m.GUARD = report_guard.ReportGuard(secrets_list=["test-only-secret"], token_required=False, reports_per_ip_daily=4)
        r = c.post("/v1/reports", json={"segment_id": "segAAA001", "kind": "rule_wrong", "reporter": "fakeinstall8888"})
        assert r.status_code == 429


def test_reports_total_row_cap(tmp_path, monkeypatch):
    m, client = _main_client(tmp_path, monkeypatch, "cap.db")
    monkeypatch.setattr(m, "REPORTS_MAX_ROWS", 5)
    with client as c:
        m.GUARD.reports_per_ip_daily = 0
        for i in range(5):
            assert c.post("/v1/reports", json={"segment_id": f"seg{i:05d}", "kind": "sign_missing",
                                               "reporter": "reporterAAAA1"}).status_code == 202
        over = c.post("/v1/reports", json={"segment_id": "segNEW001", "kind": "sign_missing", "reporter": "reporterBBBB2"})
        assert over.status_code == 503 and "capacity" in over.json()["detail"]
        # refreshing an existing vote still works at the cap
        assert c.post("/v1/reports", json={"segment_id": "seg00000", "kind": "sign_missing",
                                           "reporter": "reporterAAAA1"}).status_code == 202
        n = sqlite3.connect(tmp_path / "cap.db").execute("SELECT COUNT(*) FROM reports").fetchone()[0]
        assert n == 5


def test_departures_total_row_cap(tmp_path, monkeypatch):
    m, client = _main_client(tmp_path, monkeypatch, "dep.db")
    monkeypatch.setattr(m, "DEPARTURES_MAX_ROWS", 3)
    with client as c:
        for i in range(3):
            assert c.post("/v1/pulse/departures", json={"segment_id": f"seg{i:05d}"}).status_code == 202
        assert c.post("/v1/pulse/departures", json={"segment_id": "segNEW001"}).status_code == 503
        assert c.post("/v1/pulse/departures", json={"segment_id": "seg00000"}).status_code == 202   # existing counter may grow
        assert c.get("/v1/pulse/departures", params={"segment_id": "seg00000"}).json()["departures"] == 0   # 2 < k floor


def test_departures_publish_only_at_k_floor(tmp_path, monkeypatch):
    m, client = _main_client(tmp_path, monkeypatch, "depk.db")
    assert m.DEPARTURE_MIN_K == 5
    with client as c:
        seg = {"segment_id": "seg00000"}
        for i in range(4):
            assert c.post("/v1/pulse/departures", json=seg).status_code == 202
        r = c.get("/v1/pulse/departures", params=seg).json()
        assert r["departures"] == 0 and r["below_threshold"] is True      # 4 < 5: nothing published
        assert c.post("/v1/pulse/departures", json=seg).status_code == 202
        r = c.get("/v1/pulse/departures", params=seg).json()
        assert r["departures"] == 5 and r["below_threshold"] is False


def test_cleanup_expired_wal_and_indexes(tmp_path, monkeypatch):
    import time
    m, client = _main_client(tmp_path, monkeypatch, "ttl.db")
    cleanup = m.cleanup_expired
    monkeypatch.setattr(m, "cleanup_expired", lambda *a, **k: (0, 0))      # keep the background loop from racing this test
    with client:
        db = tmp_path / "ttl.db"
        con = sqlite3.connect(db)
        assert con.execute("PRAGMA journal_mode").fetchone()[0] == "wal"
        names = {r[0] for r in con.execute("SELECT name FROM sqlite_master WHERE type='index'")}
        assert {"reports_created", "reports_reporter_created", "departures_bucket"} <= names
        now = int(time.time())
        con.execute("INSERT INTO reports VALUES('segOLD001','rule_wrong','h',?)", (now - m.REPORT_TTL_S - 5,))
        con.execute("INSERT INTO reports VALUES('segNEW001','rule_wrong','h',?)", (now,))
        con.execute("INSERT INTO departures VALUES('segOLD001',?,1)", (now // 300 - m.DEPARTURE_KEEP_BUCKETS - 2,))
        con.execute("INSERT INTO departures VALUES('segNEW001',?,1)", (now // 300,))
        con.commit()
        assert cleanup(now) == (1, 1)
        assert cleanup(now) == (0, 0)                       # idempotent
        assert con.execute("SELECT COUNT(*) FROM reports").fetchone()[0] == 1
        # the hot queries use the new indexes
        plan = " ".join(r[3] for r in con.execute(
            "EXPLAIN QUERY PLAN SELECT COUNT(*) FROM reports WHERE reporter=? AND created>=?", ("h", 0)))
        assert "reports_reporter_created" in plan
        con.close()


def test_concurrent_writers_do_not_hit_database_is_locked(tmp_path, monkeypatch):
    import threading
    import time
    from contextlib import closing
    m, client = _main_client(tmp_path, monkeypatch, "conc.db")
    errors = []
    with client:
        def work(k):
            try:
                for i in range(60):
                    with closing(m._connect()) as con:
                        con.execute("DELETE FROM reports WHERE created < 0")     # takes the write lock like post_report
                        con.execute("INSERT OR REPLACE INTO reports VALUES(?,?,?,?)", (f"seg{k}{i:04d}", "sign_missing", f"r{k}", int(time.time())))
                        con.commit()
            except sqlite3.Error as e:
                errors.append(repr(e))
        ts = [threading.Thread(target=work, args=(k,)) for k in range(8)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        assert errors == []
        assert sqlite3.connect(tmp_path / "conc.db").execute("SELECT COUNT(*) FROM reports").fetchone()[0] == 480


def test_upstream_failures_do_not_leak_internals(monkeypatch):
    import asyncio
    import api.main as m

    class Boom:
        async def get(self, *a, **k):
            raise RuntimeError("connect to internal-host.corp:5432 as svc_user failed")
    out = asyncio.run(m.fetch_nws(Boom()))
    games = asyncio.run(m.fetch_yankee_games(Boom(), __import__("datetime").date(2026, 12, 1)))
    assert out["ok"] is False and "internal-host" not in str(out) and "svc_user" not in str(out)
    assert games["ok"] is False and "internal-host" not in str(games)


def test_unhandled_error_body_is_generic(tmp_path, monkeypatch):
    m, client = _main_client(tmp_path, monkeypatch, "err.db")
    monkeypatch.setattr(m, "build_manifest", lambda *a, **k: (_ for _ in ()).throw(RuntimeError("/srv/secret/path boom")))
    with TestClient(m.app, raise_server_exceptions=False) as c:
        r = c.get("/v1/packs/manifest")
        assert r.status_code == 500 and "secret" not in r.text and "Traceback" not in r.text
