"""Signed overrides (serial + valid_until), rollback/expiry rejection, unsupported delta, ASP calendar runway warning."""
import base64
import json
import sys
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from api import manifest_signing as ms  # noqa: E402

KEY = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
SEED_B64 = base64.b64encode(KEY.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw,
                                              serialization.NoEncryption())).decode()
PUB = base64.b64encode(KEY.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
OTHER_PUB = base64.b64encode(Ed25519PrivateKey.from_private_bytes(bytes(range(1, 33))).public_key().public_bytes(
    serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
NOW = datetime(2026, 12, 1, 15, 0, 0, tzinfo=timezone.utc)


def _signed(now=NOW, validity=600, **extra):
    doc = ms.stamp_freshness({"generated_at": "x", "asp": {"suspended": False}, **extra}, now, validity)
    return ms.sign_document(doc, KEY)


def _app(monkeypatch, tmp_path, key=None):
    import api.main as m

    async def nws(_):
        return {"ok": True, "snow_emergency_possible": False, "flood_warning": False, "alerts": []}

    async def games(_, __):
        return {"ok": True, "games": []}

    monkeypatch.setattr(m, "PACKS_DIR", tmp_path)
    monkeypatch.setattr(m, "PULSE_DB", tmp_path / "pulse.db")
    monkeypatch.setattr(m, "fetch_nws", nws)
    monkeypatch.setattr(m, "fetch_yankee_games", games)
    m.cache._d.clear()
    if key:
        monkeypatch.setenv(ms.ENV_KEY, key)
    else:
        monkeypatch.delenv(ms.ENV_KEY, raising=False)
    return m


def test_overrides_endpoint_is_signed_and_verifies(monkeypatch, tmp_path):
    m = _app(monkeypatch, tmp_path, SEED_B64)
    with TestClient(m.app) as c:
        o = c.get("/v1/status/overrides").json()
    assert o["signature"]["alg"] == "ed25519" and isinstance(o["serial"], int)
    ok, why = ms.verify_document(o, PUB, require_fresh=True)
    assert (ok, why) == (True, "ok")
    assert not ms.verify_manifest(o, OTHER_PUB)
    # tampering with the verdict-driving field breaks the signature
    o["asp"]["suspended"] = not o["asp"]["suspended"]
    assert ms.verify_document(o, PUB) == (False, "bad_signature")


def test_overrides_unsigned_without_key_keeps_working(monkeypatch, tmp_path):
    m = _app(monkeypatch, tmp_path, None)
    with TestClient(m.app) as c:
        o = c.get("/v1/status/overrides").json()
    assert "signature" not in o and {"asp", "school", "weather", "stadium", "serial", "valid_until"} <= set(o)
    assert ms.verify_document(o, PUB) == (False, "bad_signature")      # nothing to verify: unauthenticated


def test_valid_until_never_crosses_nyc_midnight(monkeypatch, tmp_path):
    m = _app(monkeypatch, tmp_path, None)
    late = datetime(2026, 12, 2, 4, 58, 0, tzinfo=timezone.utc)          # 23:58 in New York
    import asyncio
    doc = asyncio.run(_compute(m, late))
    assert doc["nyc_local_date"] == "2026-12-01"
    assert doc["valid_until"] == "2026-12-02T05:00:00Z"                  # NYC midnight, not +10 min
    mid = asyncio.run(_compute(m, datetime(2026, 12, 1, 15, 0, 0, tzinfo=timezone.utc)))
    assert mid["valid_until"] == "2026-12-01T15:10:00Z" and mid["serial"] == int(datetime(2026, 12, 1, 15, tzinfo=timezone.utc).timestamp())


async def _compute(m, now):
    import httpx
    m.http = httpx.AsyncClient()
    try:
        return await m.compute_overrides(now)
    finally:
        await m.http.aclose()


def test_serial_is_monotonic_across_generations():
    a = ms.stamp_freshness({}, NOW, 600)
    b = ms.stamp_freshness({}, NOW + timedelta(seconds=300), 600)
    assert b["serial"] > a["serial"]


def test_verify_document_rejects_expired_and_rolled_back():
    doc = _signed()
    assert ms.verify_document(doc, PUB, now=NOW + timedelta(minutes=5), require_fresh=True) == (True, "ok")
    assert ms.verify_document(doc, PUB, now=NOW + timedelta(minutes=10, seconds=30))[0]       # inside the 10 min skew allowance
    assert ms.verify_document(doc, PUB, now=NOW + timedelta(minutes=30)) == (False, "expired")
    assert ms.verify_document(doc, PUB, now=NOW, min_serial=doc["serial"]) == (True, "ok")    # same document again is fine
    assert ms.verify_document(doc, PUB, now=NOW, min_serial=doc["serial"] + 1) == (False, "stale_serial")
    # a signed document without freshness fields is not acceptable when freshness is required
    legacy = ms.sign_manifest({"generated_at": "x"}, KEY)
    assert ms.verify_document(legacy, PUB) == (True, "ok")
    assert ms.verify_document(legacy, PUB, require_fresh=True) == (False, "missing_freshness")
    assert ms.verify_document(legacy, PUB, min_serial=5) == (False, "missing_freshness")
    # freshness fields are covered by the signature: pushing valid_until out invalidates it
    forged = dict(doc, valid_until="2099-01-01T00:00:00Z")
    assert ms.verify_document(forged, PUB, now=NOW + timedelta(days=1)) == (False, "bad_signature")
    forged = dict(doc, serial=doc["serial"] + 999)
    assert ms.verify_document(forged, PUB) == (False, "bad_signature")


def test_cli_state_file_rejects_rollback(tmp_path, capsys):
    new, old = _signed(NOW + timedelta(minutes=5)), _signed(NOW)
    f_new, f_old, st = tmp_path / "new.json", tmp_path / "old.json", tmp_path / "state.json"
    f_new.write_text(json.dumps(new))
    f_old.write_text(json.dumps(old))
    now = (NOW + timedelta(minutes=6)).strftime("%Y-%m-%dT%H:%M:%SZ")
    base = ["verify"]
    assert ms._main(base + [str(f_new), PUB, "--state", str(st), "--now", now]) == 0
    assert json.loads(st.read_text())[new["signature"]["key_id"]] == new["serial"]
    assert ms._main(base + [str(f_old), PUB, "--state", str(st), "--now", now]) == 4          # rolled back
    assert "STALE_SERIAL" in capsys.readouterr().out
    assert ms._main(base + [str(f_new), PUB, "--state", str(st), "--now", now]) == 0          # replay of the newest: accepted
    expired = (NOW + timedelta(hours=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
    assert ms._main(base + [str(f_new), PUB, "--require-fresh", "--now", expired]) == 3
    assert ms._main(base + [str(f_new), OTHER_PUB, "--now", now]) == 1
    assert ms._main(["verify", str(f_new), PUB]) in (0, 3)          # legacy 2-arg form still parses (clock = real now -> expired)


def test_legacy_manifest_verify_cli_unchanged(tmp_path, capsys):
    f = tmp_path / "m.json"
    f.write_text(json.dumps(ms.sign_manifest({"generated_at": "x", "packs": []}, KEY)))
    assert ms._main(["verify", str(f), PUB]) == 0 and capsys.readouterr().out.strip() == "OK"
    assert ms._main(["verify", str(f), OTHER_PUB]) == 1


# ---- ASP calendar runway -----------------------------------------------------------------------------------------

def test_calendar_runway_warning(monkeypatch, tmp_path, capsys):
    import api.main as m
    cal = tmp_path / "cal.json"
    monkeypatch.setattr(m, "ASP_CAL_PATH", cal)
    cal.write_text(json.dumps([{"date": "2027-12-31", "name": "x", "type": "MAJOR"}]))
    assert m.warn_if_calendar_short(date(2026, 12, 1)) is None                      # 395 days left
    assert m.asp_calendar_days_remaining(date(2026, 12, 1)) == 395
    msg = m.warn_if_calendar_short(date(2027, 10, 15))                              # 77 days left
    assert msg and "77 day(s) left" in msg and "WARNING" in capsys.readouterr().out
    assert m.warn_if_calendar_short(date(2027, 10, 2)) is None                      # exactly 90 days: still fine
    assert "89 day(s) left" in m.warn_if_calendar_short(date(2027, 10, 3))          # 89: warn
    assert "ended 10 day(s) ago" in m.warn_if_calendar_short(date(2028, 1, 10))
    cal.write_text("[]")
    assert m.asp_calendar_days_remaining(date(2026, 12, 1)) is None and m.warn_if_calendar_short(date(2026, 12, 1)) is None


def test_shipped_calendar_runway_is_reported_in_overrides(monkeypatch, tmp_path):
    m = _app(monkeypatch, tmp_path, None)
    with TestClient(m.app) as c:
        assert isinstance(c.get("/v1/status/overrides").json()["calendar_days_remaining"], int)


def test_overrides_canonical_form_is_pinned_and_float_free():
    """The Dart verifier rejects floats and sorts keys by code point; pin what the Python side signs."""
    doc = ms.stamp_freshness({"asp": {"suspended": True, "name": None, "upcoming_7d": []}, "ttl_seconds": 300}, NOW, 600)
    assert ms.canonical_bytes(doc) == (
        b'{"asp":{"name":null,"suspended":true,"upcoming_7d":[]},"serial":1796137200,'
        b'"ttl_seconds":300,"valid_until":"2026-12-01T15:10:00Z"}')

    def walk(v):
        assert not isinstance(v, float)
        for x in (v.values() if isinstance(v, dict) else v if isinstance(v, list) else []):
            walk(x)
    import asyncio
    import api.main as m
    walk(asyncio.run(_compute_offline(m)))


async def _compute_offline(m):
    async def nws(_):
        return {"ok": True, "snow_emergency_possible": False, "flood_warning": False, "alerts": []}

    async def games(_, __):
        return {"ok": True, "games": [{"start_utc": datetime(2026, 12, 1, 23, tzinfo=timezone.utc), "opponent": "X", "status": "S"}]}
    orig = (m.fetch_nws, m.fetch_yankee_games)
    m.fetch_nws, m.fetch_yankee_games = nws, games
    try:
        return await _compute(m, datetime(2026, 12, 1, 20, tzinfo=timezone.utc))
    finally:
        m.fetch_nws, m.fetch_yankee_games = orig


def test_overrides_cache_does_not_cross_nyc_midnight(monkeypatch, tmp_path):
    """X-ops: a document cached before NYC midnight must not be served after it (it would carry yesterday's ASP flag)."""
    m = _app(monkeypatch, tmp_path, SEED_B64)
    real = datetime
    clock = {"now": datetime(2026, 12, 2, 4, 58, 0, tzinfo=timezone.utc)}      # 23:58 EST on Dec 1

    class FakeDT(real):
        @classmethod
        def now(cls, tz=None):
            return clock["now"].astimezone(tz) if tz else clock["now"]

    monkeypatch.setattr(m, "datetime", FakeDT)
    with TestClient(m.app) as c:
        a = c.get("/v1/status/overrides").json()
        clock["now"] = datetime(2026, 12, 2, 5, 1, 0, tzinfo=timezone.utc)     # 00:01 EST on Dec 2, inside the 300 s TTL
        b = c.get("/v1/status/overrides").json()
    assert a["nyc_local_date"] == "2026-12-01" and b["nyc_local_date"] == "2026-12-02"
    assert ms.verify_document(b, PUB, require_fresh=True, now=clock["now"]) == (True, "ok")


def test_unknown_borough_error_does_not_echo_input(monkeypatch, tmp_path):
    m = _app(monkeypatch, tmp_path)
    with TestClient(m.app) as c:
        r = c.get("/v1/packs/download/<script>alert(1)</script>")
    assert r.status_code == 404 and "script" not in r.text


def test_metrics_report_ready_bucket_rate_limits(monkeypatch, tmp_path):
    from api import hardening
    assert 'bucket="ready"' in hardening.Metrics().render()


def test_real_manifest_endpoint_is_stamped_and_passes_the_phone_checks(monkeypatch, tmp_path):
    """Regression for the 0.8.0 audit: the app requires serial + valid_until on a pinned-key manifest, so the REAL endpoint
    must emit both inside the signed body (a hand-made fixture hid that the server did not)."""
    m = _app(monkeypatch, tmp_path, key=SEED_B64)
    import sqlite3
    con = sqlite3.connect(tmp_path / "bronx_curbs_seed.db")
    con.execute("CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT)")
    con.executemany("INSERT INTO meta VALUES(?,?)", [("schema_version", "3"), ("built_at", "2026-12-01T00:00:00Z"), ("source", "test")])
    con.commit()
    con.close()
    with TestClient(m.app) as c:
        r = c.get("/v1/packs/manifest")
    assert r.status_code == 200
    doc = r.json()
    assert isinstance(doc["serial"], int) and doc["valid_until"].endswith("Z")
    ok, reason = ms.verify_document(doc, PUB, require_fresh=True)
    assert (ok, reason) == (True, "ok")
    doc["packs"][0]["sha256"] = "00" * 32  # tampering after signing
    assert ms.verify_document(doc, PUB, require_fresh=True)[0] is False


def test_unsigned_manifest_still_carries_freshness_fields(monkeypatch, tmp_path):
    m = _app(monkeypatch, tmp_path)
    with TestClient(m.app) as c:
        doc = c.get("/v1/packs/manifest").json()
    assert "signature" not in doc and "serial" in doc and "valid_until" in doc
